import AppKit
import Foundation
import SymlCapture
import SymlCore
import Synchronization
import Testing

@testable import SymlApp

@MainActor @Suite struct EditorWindowTests {
    let folder: URL
    let package: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("EditorWindowTests-\(UUID().uuidString)")
        package = folder.appendingPathComponent("Recording 2026-12-19 14.12.syml")
        let project = Project(
            recording: Recording(video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080),
            duration: .milliseconds(42_000))
        try ProjectFile.save(project, package: package)
        let media = package.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try Data([0]).write(to: media.appendingPathComponent("screen.mov"))
    }

    @Test func opensAtTheDefaultSizeAndNeverSmallerThanTheMinimum() throws {
        let controller = EditorWindowController(model: EditorModel(try EditorPackage.open(package)))
        let window = controller.window
        #expect(window.contentRect(forFrameRect: window.frame).size == NSSize(width: 1440, height: 900))
        #expect(window.contentMinSize == NSSize(width: 1120, height: 760))
        #expect(window.titleVisibility == .hidden)
        #expect(window.styleMask.contains(.fullSizeContentView))
    }

    /// A recording under way must not show it, not even as it appears.
    @Test func aWindowMadeWhileRecordingIsNotShared() throws {
        // Named apart from the windows of other tests, which are the same app's.
        let own = folder.appendingPathComponent("\(UUID().uuidString).syml")
        try FileManager.default.moveItem(at: package, to: own)
        let model = EditorModel(try EditorPackage.open(own))
        let sharing = OwnWindowSharing { NSApplication.shared.windows.filter { $0.title == model.name } }
        sharing.stop()
        let controller = EditorWindowController(model: model)
        #expect(controller.window.sharingType == .none)
        sharing.resume()
        #expect(controller.window.sharingType == .readOnly)
    }

    @Test func theWindowHasATimelineForItsOwnEditor() throws {
        let controller = EditorWindowController(model: EditorModel(try EditorPackage.open(package)))
        #expect(controller.timeline.editor === controller.model)
        // A marked span that is too long to cut says why under the preview.
        #expect(!controller.timeline.cutLeavesTooLittle)
        controller.timeline.markSpan(from: .zero, to: .milliseconds(41_800))
        #expect(controller.timeline.cutLeavesTooLittle)
        #expect(EditorStatus.tooLittleLeft.text == "At least 0.5 s has to stay.")
    }

    @Test func theHeaderStartsAtItsMarginInFullScreen() throws {
        let controller = EditorWindowController(model: EditorModel(try EditorPackage.open(package)))
        let windowed = controller.chrome.leadingInset
        #expect(windowed > 20)
        controller.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification))
        #expect(controller.chrome.leadingInset == 20)
        controller.windowWillExitFullScreen(Notification(name: NSWindow.willExitFullScreenNotification))
        #expect(controller.chrome.leadingInset == windowed)

        controller.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification))
        controller.windowDidFailToEnterFullScreen(controller.window)
        #expect(controller.chrome.leadingInset == windowed)
    }

    @Test func keysNothingElseTookMoveThePreview() throws {
        let controller = EditorWindowController(model: EditorModel(try EditorPackage.open(package)))
        let playback = try #require(controller.model.playback)
        func press(
            _ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = [], isARepeat: Bool = false
        ) throws {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                    windowNumber: controller.window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: isARepeat, keyCode: code))
            controller.window.keyDown(with: event)
        }
        try press(124, "\u{F703}", [.function, .numericPad])
        #expect(playback.frameIndex == 1)
        try press(124, "\u{F703}", [.shift, .function, .numericPad])
        #expect(playback.frameIndex == 1 + playback.plan.framesPerSecond)
        try press(115, "\u{F729}", [.function])
        #expect(playback.playhead == .zero)
        // ⌘→ belongs to the menus, not the preview.
        try press(124, "\u{F703}", [.command, .function, .numericPad])
        #expect(playback.playhead == .zero)
        try press(49, " ")
        #expect(playback.isPlaying)
        // Holding Space down repeats the key: that neither pauses nor plays again.
        try press(49, " ", isARepeat: true)
        #expect(playback.isPlaying)
        try press(49, " ")
        #expect(!playback.isPlaying)
    }

    @Test func keysNothingElseTookWorkTheTimeline() throws {
        let controller = EditorWindowController(model: EditorModel(try EditorPackage.open(package)))
        let timeline = controller.timeline
        func press(
            _ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = [], isARepeat: Bool = false
        ) throws {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                    windowNumber: controller.window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: isARepeat, keyCode: code))
            controller.window.keyDown(with: event)
        }
        let span = TimeRange(start: .milliseconds(10_000), end: .milliseconds(14_000))
        timeline.movePlayhead(to: span.start)
        try press(34, "i")
        timeline.movePlayhead(to: span.end)
        try press(31, "o")
        #expect(timeline.mark == TimelineMark(start: span.start, end: span.end))
        // ⌘C belongs to the menus, not the timeline.
        try press(8, "c", [.command])
        #expect(controller.model.project.timeline.cuts.isEmpty)
        try press(8, "c")
        #expect(controller.model.project.timeline.cuts.map(\.range) == [span])

        timeline.selectSplice(try #require(timeline.film.splices.first).id)
        try press(53, "\u{1B}")
        #expect(timeline.selection == nil)
        timeline.selectSplice(try #require(timeline.film.splices.first).id)
        try press(51, "\u{7F}")
        #expect(controller.model.project.timeline.cuts.isEmpty)

        // With nothing marked C cuts at the playhead, once however long it is held.
        timeline.movePlayhead(to: span.start)
        try press(8, "c")
        timeline.movePlayhead(to: span.end)
        try press(8, "c", isARepeat: true)
        #expect(controller.model.project.timeline.splits.map(\.time) == [span.start])
        try press(8, "c")
        try press(51, "\u{7F}")
        #expect(controller.model.project.timeline.cuts.map(\.range) == [span])
    }

    /// Looking closer changes nothing in the video, so it goes on while an MP4 saves.
    @Test func thePreviewsZoomKeysWorkWhileAnMP4Saves() async throws {
        let fake = MP4SaverTests.FakeExport()
        let controller = try savingController(fake)
        let (zoom, playback) = (controller.previewZoom, try #require(controller.model.playback))
        zoom.fit = PreviewFit(stage: CGSize(width: 1120, height: 594), savedWidth: 1920, savedHeight: 1080, scale: 2)
        func press(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) throws {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                    windowNumber: controller.window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            controller.window.keyDown(with: event)
        }
        controller.model.saveMP4()
        try press(6, "z")
        #expect(zoom.zoom.amount == 2)
        let before = zoom.zoom
        try press(124, "\u{F703}", [.option, .function, .numericPad])
        #expect(zoom.zoom != before)
        #expect(playback.playhead == .zero)
        // ⌘Z is Undo's.
        try press(6, "z", [.command])
        #expect(zoom.zoom.isZoomed)
        try press(6, "z")
        #expect(!zoom.zoom.isZoomed)
        await settle()
        fake.end(.failure(.cancelled))
        await settle()
    }

    /// Takes every key, as a slider with the keyboard takes the arrows.
    private final class KeyTaker: NSView {
        var taken = 0
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) { taken += 1 }
    }

    @Test func optionWithAnArrowMovesThePreviewWhereverTheKeyboardIs() throws {
        let controller = EditorWindowController(model: EditorModel(try EditorPackage.open(package)))
        let (window, zoom) = (controller.window, controller.previewZoom)
        zoom.fit = PreviewFit(stage: CGSize(width: 1120, height: 594), savedWidth: 1920, savedHeight: 1080, scale: 2)
        func press(_ modifiers: NSEvent.ModifierFlags) throws {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers.union([.function, .numericPad]),
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{F703}",
                    charactersIgnoringModifiers: "\u{F703}", isARepeat: false, keyCode: 124))
            window.sendEvent(event)
        }
        let taker = KeyTaker()
        let content = try #require(window.contentView)
        content.addSubview(taker)
        #expect(window.makeFirstResponder(taker))
        // At Fit there is nothing to move, and it still does not reach the slider.
        try press(.option)
        #expect(taker.taken == 0)
        zoom.toggle()
        let before = zoom.zoom
        try press(.option)
        #expect(zoom.zoom != before)
        #expect(taker.taken == 0)
        try press([])
        #expect(taker.taken == 1)
        // With Shift it has no meaning while the preview is zoomed in, and the slider gets none
        // of it.
        let looked = zoom.zoom
        try press([.option, .shift])
        #expect(taker.taken == 1)
        #expect(zoom.zoom == looked)

        // In a field it goes to the next word.
        let field = NSTextField(string: "56 px")
        content.addSubview(field)
        #expect(window.makeFirstResponder(field))
        let typing = zoom.zoom
        try press(.option)
        #expect(zoom.zoom == typing)
        window.close()
    }

    /// An editor whose full-screen preview stays off screen and comes and goes at once.
    func lookingController(_ model: EditorModel? = nil) throws -> EditorWindowController {
        let controller = EditorWindowController(model: try model ?? EditorModel(try EditorPackage.open(package)))
        controller.fullScreen.showsWindow = false
        controller.fullScreen.isStill = { true }
        controller.window.contentView?.layoutSubtreeIfNeeded()
        return controller
    }

    func press(
        _ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow,
        isARepeat: Bool = false
    ) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: isARepeat, keyCode: code))
        if !window.performKeyEquivalent(with: event) { window.keyDown(with: event) }
    }

    @Test func fShowsThePreviewOverTheDisplayAndGoesBack() throws {
        let controller = try lookingController()
        let fullScreen = controller.fullScreen
        try press(3, "f", in: controller.window)
        #expect(fullScreen.isOn)
        let window = try #require(fullScreen.window)
        #expect(NSScreen.screens.contains { $0.frame == window.frame })
        #expect(window.level.rawValue > NSWindow.Level.mainMenu.rawValue)
        #expect(window.canBecomeKey)
        // Holding F down neither goes back nor comes again.
        try press(3, "f", in: window, isARepeat: true)
        #expect(fullScreen.isOn)

        for (code, characters, modifiers) in [
            (UInt16(3), "f", NSEvent.ModifierFlags()), (53, "\u{1B}", []), (13, "w", .command),
        ] {
            if !fullScreen.isOn { fullScreen.goIn() }
            try press(code, characters, modifiers, in: try #require(fullScreen.window))
            #expect(!fullScreen.isOn)
            #expect(fullScreen.window == nil)
        }
        // On a Russian layout the key types a W only with ⌘.
        fullScreen.goIn()
        let russian = try #require(fullScreen.window)
        let close = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: russian.windowNumber, context: nil, characters: "w", charactersIgnoringModifiers: "ц",
                isARepeat: false, keyCode: 13))
        #expect(russian.performKeyEquivalent(with: close))
        #expect(!fullScreen.isOn)

        // The keyboard stays where it was. The button gets it back only if it had it: after a click
        // Space would press it again.
        #expect(fullScreen.returned == .init(count: 4))
        fullScreen.goIn(keyboard: true)
        fullScreen.goBack()
        #expect(fullScreen.returned == .init(count: 5, keyboard: true))
        fullScreen.goIn()
        fullScreen.goBack()
        #expect(fullScreen.returned == .init(count: 6))
        controller.window.close()
    }

    /// For looking only: what plays and what looks closer works, and nothing that edits.
    @Test func theFullScreenPreviewTakesOnlyTheKeysForLooking() throws {
        let controller = try lookingController()
        let (model, zoom) = (controller.model, controller.previewZoom)
        let playback = try #require(model.playback)
        let span = TimeRange(start: .milliseconds(10_000), end: .milliseconds(14_000))
        controller.timeline.markSpan(from: span.start, to: span.end)
        controller.timeline.cut()
        let splice = try #require(controller.timeline.film.splices.first)
        controller.timeline.movePlayhead(to: .zero)
        controller.timeline.markSpan(from: .milliseconds(20_000), to: .milliseconds(24_000))
        controller.fullScreen.goIn()
        let window = try #require(controller.fullScreen.window)
        window.contentView?.layoutSubtreeIfNeeded()
        let before = model.project
        for (code, characters) in [(UInt16(8), "c"), (51, "\u{7F}"), (33, "["), (30, "]"), (34, "i"), (31, "o")] {
            let event = try key(code, characters)
            #expect(window.onUnhandledKey?(event) == false)
        }
        #expect(model.project == before)

        // To the splice, which shows on the strip, and back to the start.
        try press(125, "\u{F701}", [.function, .numericPad], in: window)
        #expect(abs((playback.playhead - splice.position).seconds) < 0.1)
        try press(126, "\u{F700}", [.function, .numericPad], in: window)
        #expect(playback.playhead == .zero)
        #expect(model.project == before)

        try press(124, "\u{F703}", [.function, .numericPad], in: window)
        #expect(playback.frameIndex == 1)
        try press(119, "\u{F72B}", [.function], in: window)
        #expect(playback.playhead == playback.lastFrameTime)
        try press(115, "\u{F729}", [.function], in: window)
        #expect(playback.playhead == .zero)
        try press(49, " ", in: window)
        #expect(playback.isPlaying)
        try press(6, "z", in: window)
        #expect(zoom.zoom.text == "2×")
        // Both carry over.
        controller.fullScreen.goBack()
        #expect(playback.isPlaying)
        #expect(zoom.zoom.text == "2×")
        playback.pause()
        controller.window.close()
    }

    private func key(_ code: UInt16, _ characters: String) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    @Test func thePictureGoesToTheDisplayAndBack() throws {
        let controller = try lookingController()
        let home = try #require(controller.fullScreen.pane)
        let fit = try #require(home.fit)
        #expect(home.picture.window === controller.window)
        controller.fullScreen.goIn()
        let window = try #require(controller.fullScreen.window)
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(home.picture.window === window)
        #expect(controller.previewZoom.fit?.view == window.frame.size)
        // The editor keeps its own room for when the picture is back.
        #expect(home.fit == fit)
        controller.fullScreen.goBack()
        #expect(home.picture.window === controller.window)
        #expect(home.picture.frame == fit.frame)
        #expect(controller.previewZoom.fit == fit)
        controller.window.close()
    }

    @Test func aPreviewThatFailsInFullScreenGoesBackToTheEditor() async throws {
        let controller = try lookingController()
        controller.fullScreen.goIn()
        try #require(controller.fullScreen.window).contentView?.layoutSubtreeIfNeeded()
        #expect(controller.fullScreen.isOn)
        controller.model.previewFailed()
        for _ in 0..<500 where controller.fullScreen.isOn {
            controller.fullScreen.window?.contentView?.layoutSubtreeIfNeeded()
            turnRunLoop()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!controller.fullScreen.isOn)
        #expect(controller.fullScreen.window == nil)
        #expect(!controller.fullScreen.canGoIn)
        controller.window.close()
    }

    @Test func escInTheFullScreenPreviewDoesNotStopASave() async throws {
        let fake = MP4SaverTests.FakeExport()
        let model = EditorModel(
            try EditorPackage.open(package), exporting: fake.make(),
            savesTo: { .folder(URL(fileURLWithPath: "/Users/someone/Movies/Syml"), "~/Movies/Syml") })
        let controller = try lookingController(model)
        model.saveMP4()
        #expect(model.saver.isSaving)
        try press(3, "f", in: controller.window)
        try press(53, "\u{1B}", in: try #require(controller.fullScreen.window))
        #expect(!controller.fullScreen.isOn)
        controller.fullScreen.goIn()
        try press(13, "w", .command, in: try #require(controller.fullScreen.window))
        #expect(!controller.fullScreen.isOn)
        #expect(model.saver.isSaving)
        #expect(model.saver.closeQuestion == nil)
        // Held a little longer, neither reaches the editor.
        try press(13, "w", .command, in: controller.window, isARepeat: true)
        #expect(model.saver.closeQuestion == nil)
        controller.fullScreen.goIn()
        try press(53, "\u{1B}", in: try #require(controller.fullScreen.window))
        try press(53, "\u{1B}", in: controller.window, isARepeat: true)
        #expect(model.saver.isSaving)
        #expect(controller.window.heldKey == 53)
        try press(124, "\u{F703}", in: controller.window)
        #expect(controller.window.heldKey == nil)
        await settle()
        fake.end(.failure(.cancelled))
        await settle()
    }

    /// With the picture over the display the menus keep what looks, and lose what edits.
    @Test func theMenusOnlyLookWhileThePreviewIsFullScreen() throws {
        let controller = try lookingController()
        let focus = EditorFocus()
        focus.set(controller, isFullScreen: false)
        #expect(focus.canSave && focus.canTrim && focus.canShowFullScreen)
        focus.set(controller, isFullScreen: true)
        #expect(!focus.canSave && !focus.canTrim && !focus.canUndo && !focus.canZoomIn)
        #expect(focus.canZoomPreview && focus.canShowFullScreen)
        focus.showFullScreen()
        #expect(controller.fullScreen.isOn)
        focus.showFullScreen()
        #expect(!controller.fullScreen.isOn)
        focus.clear()
        #expect(!focus.canShowFullScreen)
        controller.window.close()
    }

    @Test func theToolbarsShortcutsGoBackFromFullScreen() async throws {
        let windows = EditorWindows(showsWindows: false)
        await windows.open(package)
        let controller = try #require(windows.controller(for: package))
        controller.window.contentView?.layoutSubtreeIfNeeded()
        // Also while it would still be growing.
        controller.fullScreen.isStill = { false }
        controller.fullScreen.goIn()
        #expect(controller.fullScreen.isOn)
        // Off screen it is not in front, so it covered nothing.
        #expect(windows.leaveFullScreenPreview() == nil)
        #expect(!controller.fullScreen.isOn)

        // An alert that comes by itself would be under it too.
        controller.fullScreen.goIn()
        windows.alerts.willShow()
        #expect(!controller.fullScreen.isOn)
        controller.window.close()
    }

    @Test func keysDoNothingWhileAnMP4Saves() async throws {
        let fake = MP4SaverTests.FakeExport()
        let model = EditorModel(
            try EditorPackage.open(package), exporting: fake.make(),
            savesTo: { .folder(URL(fileURLWithPath: "/Users/someone/Movies/Syml"), "~/Movies/Syml") })
        let controller = EditorWindowController(model: model)
        let playback = try #require(model.playback)
        model.saveMP4()
        for (code, characters) in [(UInt16(49), " "), (124, "\u{F703}"), (119, "\u{F72B}")] {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: controller.window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            controller.window.keyDown(with: event)
        }
        #expect(!playback.isPlaying)
        #expect(playback.playhead == .zero)
        for _ in 0..<20 { await Task.yield() }
        fake.end(.failure(.cancelled))
        for _ in 0..<20 { await Task.yield() }
    }

    func savingController(_ fake: MP4SaverTests.FakeExport) throws -> EditorWindowController {
        let model = EditorModel(
            try EditorPackage.open(package), exporting: fake.make(),
            savesTo: { .folder(URL(fileURLWithPath: "/Users/someone/Movies/Syml"), "~/Movies/Syml") })
        return EditorWindowController(model: model)
    }

    func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    @Test func closingWhileAnMP4SavesAsksAndKeepSavingStaysOpen() async throws {
        let fake = MP4SaverTests.FakeExport()
        let controller = try savingController(fake)
        #expect(controller.windowShouldClose(controller.window))
        controller.model.saveMP4()
        await settle()
        #expect(!controller.windowShouldClose(controller.window))
        #expect(controller.model.saver.isAskingToClose)
        controller.model.saver.keepSaving()
        fake.end(.success(MP4SaverTests().saved()))
        await settle()
        #expect(controller.window.contentView != nil)
    }

    /// SwiftUI puts a changed view in place when the run loop turns.
    func turnRunLoop() {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    }

    @Test func escWhileAskedToCloseKeepsSaving() async throws {
        let fake = MP4SaverTests.FakeExport()
        let controller = try savingController(fake)
        controller.model.saveMP4()
        await settle()
        #expect(!controller.windowShouldClose(controller.window))
        #expect(controller.model.saver.isAskingToClose)
        turnRunLoop()
        let esc = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: controller.window.windowNumber, context: nil, characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
        controller.window.keyDown(with: esc)
        #expect(!controller.model.saver.isAskingToClose)
        #expect(controller.model.saver.isSaving)
        fake.end(.success(MP4SaverTests().saved()))
        await settle()
        #expect(controller.window.contentView != nil)
    }

    /// Return and every other way out of the field apply the number. Only Esc drops it.
    @Test func aValueTypedInTheInspectorIsAppliedUnlessEscDropsIt() throws {
        let controller = EditorWindowController(model: EditorModel(try EditorPackage.open(package)))
        let (window, inspector) = (controller.window, controller.inspector)
        defer { window.close() }
        func press(_ code: UInt16, _ characters: String) throws {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                    keyCode: code))
            window.sendEvent(event)
            turnRunLoop()
        }
        func field() throws -> NSTextView {
            turnRunLoop()
            return try #require(window.firstResponder as? NSTextView)
        }

        turnRunLoop()
        inspector.beginTyping(.padding)
        // The whole value is selected, so typing replaces it.
        let first = try field()
        #expect(first.string == "12")
        #expect(first.selectedRange().length == 2)
        // Without a type macOS 26 would offer a code from a message here.
        #expect((first.delegate as? NSTextField)?.contentType == .syml)
        try press(29, "0")
        #expect(first.string == "0")
        #expect(inspector.value(of: .padding) == 12)
        // The Edit menu's Undo and Redo are the field's own. What they leave there is what
        // Return applies, also when the window is drawn again in between.
        for (redo, text) in [(false, "12"), (true, "0"), (false, "12")] {
            controller.undoTyping(redo: redo)
            turnRunLoop()
            #expect(first.string == text)
            #expect(inspector.typed == text)
            window.appearance = NSAppearance(named: redo ? .darkAqua : .aqua)
            turnRunLoop()
            #expect(first.string == text)
        }
        try press(36, "\r")
        #expect(inspector.typing == nil)
        #expect(!controller.model.canUndo)

        inspector.beginTyping(.padding)
        _ = try field()
        try press(29, "0")
        for redo in [false, true] {
            controller.undoTyping(redo: redo)
            turnRunLoop()
        }
        try press(36, "\r")
        #expect(inspector.typing == nil)
        #expect(inspector.value(of: .padding) == 0)

        inspector.beginTyping(.padding)
        _ = try field()
        try press(28, "8")
        try press(53, "\u{1b}")
        #expect(inspector.typing == nil)
        #expect(inspector.value(of: .padding) == 0)
        controller.model.undo()
        #expect(inspector.value(of: .padding) == 12)

        // A press in the empty foot of the inspector, which takes no keyboard focus.
        inspector.beginTyping(.padding)
        _ = try field()
        try press(28, "8")
        let foot = CGPoint(x: window.frame.width - 40, y: EditorView.timelineHeight + 20)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(
                try #require(
                    NSEvent.mouseEvent(
                        with: type, location: foot, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        }
        turnRunLoop()
        #expect(inspector.typing == nil)
        #expect(!(window.firstResponder is NSTextView))
        #expect(inspector.value(of: .padding) == 8)

        inspector.beginTyping(.corners)
        _ = try field()
        try press(23, "5")
        try press(48, "\t")
        #expect(inspector.typing == nil)
        #expect(inspector.value(of: .corners) == 5)
        // One step each: the field losing the keyboard after the number is applied adds none.
        controller.model.undo()
        #expect(inspector.value(of: .corners) == 10)
        controller.model.undo()
        #expect(inspector.value(of: .padding) == 12)

        inspector.beginTyping(.padding)
        _ = try field()
        try press(28, "8")
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        #expect(inspector.value(of: .padding) == 8)
        turnRunLoop()
        controller.model.undo()
        #expect(inspector.value(of: .padding) == 12)
    }

    @Test func stopAndCloseClosesTheWindowOnceTheSaveHasEnded() async throws {
        let fake = MP4SaverTests.FakeExport()
        let controller = try savingController(fake)
        var closed = 0
        controller.onClose = { closed += 1 }
        var quit = 0
        controller.model.saveMP4()
        await settle()
        let asked = controller.askToClose(then: { quit += 1 })
        #expect(asked)
        controller.model.saver.confirmClose()
        #expect(closed == 0)
        fake.end(.failure(.cancelled))
        await settle()
        #expect(closed == 1)
        #expect(quit == 1)
    }

    @Test func closingTheWindowTakesDownItsViews() throws {
        let controller = EditorWindowController(model: EditorModel(try EditorPackage.open(package)))
        #expect(controller.window.contentView != nil)
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        #expect(controller.window.contentView == nil)
    }

    @Test func isNamedForTheRecording() throws {
        let window = EditorWindowController(model: EditorModel(try EditorPackage.open(package))).window
        #expect(window.title == "Recording 2026-12-19 14.12")
        #expect(window.accessibilityTitle() == "Syml editor, Recording 2026-12-19 14.12")
    }

    @Test func openingARecordingTwiceGivesOneWindow() async throws {
        let windows = EditorWindows(showsWindows: false)
        await windows.open(package)
        let first = try #require(windows.controller(for: package))
        defer { first.window.close() }

        let link = folder.appendingPathComponent("link.syml")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: package)
        await windows.open(link)
        #expect(windows.controller(for: link) === first)
    }

    @Test func openingClearsHalfWrittenProjectsACrashLeft() async throws {
        let leftover = package.appendingPathComponent(".project.json.\(UUID().uuidString).partial")
        try Data("{".utf8).write(to: leftover)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: leftover.path)
        let windows = EditorWindows(showsWindows: false)
        await windows.open(package)
        let controller = try #require(windows.controller(for: package))
        defer { controller.window.close() }
        #expect(!FileManager.default.fileExists(atPath: leftover.path))
    }

    @Test func undoInTheMenuGoesToTheEditorInFront() async throws {
        let windows = EditorWindows(showsWindows: false)
        await windows.open(package)
        let controller = try #require(windows.controller(for: package))
        #expect(windows.focus.model == nil)
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        #expect(windows.focus.model === controller.model)
        #expect(windows.focus.timeline === controller.timeline)
        #expect(windows.focus.inspector === controller.inspector)
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        #expect(windows.focus.model == nil)
        #expect(windows.focus.timeline == nil)

        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        controller.window.close()
        #expect(windows.focus.model == nil)
        #expect(windows.focus.timeline == nil)
    }

    @Test func reopeningRightAfterClosingStartsFromTheLastEdit() async throws {
        let windows = EditorWindows(showsWindows: false)
        await windows.open(package)
        let first = try #require(windows.controller(for: package))
        try first.model.apply(.setPadding(0))
        first.window.close()
        #expect(windows.controller(for: package) == nil)

        await windows.open(package)
        let second = try #require(windows.controller(for: package))
        defer { second.window.close() }
        #expect(second !== first)
        #expect(second.model.project == first.model.project)
    }

    @Test func quittingWaitsForEverySaveOfAPackageClosedTwice() async throws {
        let windows = EditorWindows(showsWindows: false)
        await windows.open(package)
        let first = try #require(windows.controller(for: package))
        try first.model.apply(.setPadding(0))
        first.window.close()
        await windows.open(package)
        let second = try #require(windows.controller(for: package))
        try second.model.apply(.setPadding(10 / Style.referenceSize))
        second.window.close()

        await windows.saveAll()
        #expect(try ProjectFile.load(package: package) == second.model.project)
    }

    /// Each write waits until the other one has begun, as neither could if they took turns.
    @Test func quittingWritesTheEditsOfEveryWindowAtOnce() async throws {
        let other = folder.appendingPathComponent("Other.syml")
        try FileManager.default.copyItem(at: package, to: other)
        let begun = Atomic(0)
        let windows = EditorWindows(
            showsWindows: false,
            makeModel: { opened, _ in
                let write: @Sendable (Project) throws -> Void = { [package = opened.package] in
                    begun.add(1, ordering: .relaxed)
                    let end = ContinuousClock.now + .seconds(60)
                    while begun.load(ordering: .relaxed) < 2 {
                        guard ContinuousClock.now < end else { throw CancellationError() }
                        Thread.sleep(forTimeInterval: 0.005)
                    }
                    try package.write($0)
                }
                // Only quitting writes here, never the half second after an edit.
                let autosave = ProjectAutosave(write: write, wait: { try? await Task.sleep(for: .seconds(600)) })
                return EditorModel(opened, autosave: autosave)
            })
        for url in [package, other] {
            await windows.open(url)
            try #require(windows.controller(for: url)).model.apply(.setPadding(0))
        }
        await windows.saveAll()
        for url in [package, other] {
            #expect(try ProjectFile.load(package: url).style.padding == 0)
            windows.controller(for: url)?.window.close()
        }
    }

    @Test func aRenamedRecordingIsStillTheOpenOne() async throws {
        let windows = EditorWindows(showsWindows: false)
        await windows.open(package)
        let first = try #require(windows.controller(for: package))
        defer { first.window.close() }

        let renamed = folder.appendingPathComponent("Renamed.syml")
        try FileManager.default.moveItem(at: package, to: renamed)
        await windows.open(renamed)
        #expect(windows.controller(for: renamed) === first)
    }

    /// A window whose finished MP4 is on the way to a slow disk.
    func movingWindow(
        _ fake: MP4SaverTests.FakeExport, beforeTheMove: (EditorWindowController) -> Void = { _ in }
    ) async throws -> (EditorWindows, EditorWindowController) {
        let windows = EditorWindows(
            showsWindows: false,
            makeModel: { opened, _ in
                EditorModel(
                    opened, exporting: fake.make(),
                    savesTo: { .folder(URL(fileURLWithPath: "/Users/someone/Movies/Syml"), "~/Movies/Syml") })
            })
        await windows.open(package)
        let controller = try #require(windows.controller(for: package))
        controller.model.saver.moveLimit = .zero
        controller.model.saveMP4()
        await settle()
        beforeTheMove(controller)
        let progress = try #require(fake.progress)
        progress(.moving)
        await settle()
        return (windows, controller)
    }

    /// Answers the question about closing with Close.
    func close(_ controller: EditorWindowController) {
        #expect(!controller.windowShouldClose(controller.window))
        controller.model.saver.confirmClose()
    }

    @Test func anMP4LostAfterItsWindowClosedIsSaid() async throws {
        let fake = MP4SaverTests.FakeExport()
        let (windows, controller) = try await movingWindow(fake)
        close(controller)
        while windows.hasOpenWindow { try await Task.sleep(for: .milliseconds(5)) }
        // Opened again, the recording has a window that knows nothing of that save.
        await windows.open(package)
        let second = try #require(windows.controller(for: package))
        defer { second.window.close() }
        await settle()
        #expect(windows.alerts.alert == nil)
        fake.end(.failure(.writeFailed("gone")))
        while windows.alerts.alert == nil { try await Task.sleep(for: .milliseconds(5)) }
        let alert = try #require(windows.alerts.alert)
        #expect(alert.messageText == "Could not write to ~/Movies/Syml. The MP4 was not saved.")
        #expect(alert.informativeText == second.model.name)
        alert.buttons[0].performClick(nil)
        while windows.alerts.alert != nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// The window closes as the move fails, and takes the line that says so with it.
    @Test func anMP4LostAsItsWindowClosesIsSaidToo() async throws {
        let fake = MP4SaverTests.FakeExport()
        let (windows, controller) = try await movingWindow(fake)
        controller.model.saver.moveLimit = .seconds(600)
        close(controller)
        #expect(windows.hasOpenWindow)
        fake.end(.failure(.diskFull))
        while windows.alerts.alert == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!windows.hasOpenWindow)
        let alert = try #require(windows.alerts.alert)
        #expect(alert.messageText == "Could not write to ~/Movies/Syml. The MP4 was not saved.")
        alert.buttons[0].performClick(nil)
        while windows.alerts.alert != nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// Nothing is said of one that was saved, that its own window can say, as Syml quits, or
    /// after Stop and close, also when that came too late to stop it.
    @Test(arguments: ["saved", "open", "quitting", "stopped"])
    func anMP4IsNotCalledLostWithoutNeed(when: String) async throws {
        let fake = MP4SaverTests.FakeExport()
        let (windows, controller) = try await movingWindow(fake) { controller in
            controller.model.saver.closeLimit = .zero
            guard when == "stopped" else { return }
            close(controller)
        }
        switch when {
        case "saved": close(controller)
        case "quitting":
            let asked = windows.askToQuit(then: { windows.isQuitting = true })
            #expect(asked)
            controller.model.saver.confirmClose()
        default: break
        }
        while when != "open", windows.hasOpenWindow { try await Task.sleep(for: .milliseconds(5)) }
        fake.end(when == "saved" ? .success(MP4SaverTests().saved()) : .failure(.writeFailed("gone")))
        await windows.finishMoves()
        await settle()
        #expect(windows.alerts.alert == nil)
        if when == "open" {
            #expect(controller.model.saver.status == .cantWrite(folder: "~/Movies/Syml"))
            // Nor once that window closes.
            controller.window.close()
            await settle()
            #expect(windows.alerts.alert == nil)
        }
    }

    @Test func quittingWaitsForAnMP4ThatIsStillBeingMoved() async throws {
        let fake = MP4SaverTests.FakeExport()
        let (windows, controller) = try await movingWindow(fake)
        let saver = controller.model.saver
        let asked = windows.askToQuit(then: {})
        #expect(asked)
        #expect(saver.closeQuestion == .quitBeforeSaved)
        saver.confirmClose()
        while windows.hasOpenWindow { try await Task.sleep(for: .milliseconds(5)) }

        var isOver = false
        let quitting = Task {
            await windows.finishMoves()
            isOver = true
        }
        await settle()
        #expect(!isOver)
        fake.end(.success(MP4SaverTests().saved()))
        await quitting.value
        #expect(saver.lastSaved != nil)
    }

    @Test func quittingWaitsForTheSaveOfAWindowThatJustClosed() async throws {
        let windows = EditorWindows(showsWindows: false)
        await windows.open(package)
        let controller = try #require(windows.controller(for: package))
        try controller.model.apply(.setPadding(0))
        controller.window.close()
        await windows.saveAll()
        #expect(try ProjectFile.load(package: package) == controller.model.project)
    }
}

import AppKit
import Foundation
import Testing

@testable import ClipCutApp

@Suite struct DisplayPickTests {
    static func display(_ id: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat = 1000) -> BarDisplay {
        let frame = CGRect(x: x, y: y, width: width, height: 800)
        return BarDisplay(id: id, name: "Display \(id)", frame: frame, visible: frame)
    }

    /// Two beside each other, and one above the first.
    let displays = [display("main", 0, 0), display("right", 1000, 100), display("above", 0, 800)]

    @Test func theArrowsGoLeftToRightThenTopToBottomAndRound() {
        var id: String? = "above"
        var seen: [String?] = []
        for _ in 0..<3 {
            id = DisplayPick.step(from: id, by: 1, in: displays)?.id
            seen.append(id)
        }
        #expect(seen == ["main", "right", "above"])
        #expect(DisplayPick.step(from: "above", by: -1, in: displays)?.id == "right")
        #expect(DisplayPick.step(from: "unplugged", by: 1, in: displays)?.id == "above")
        #expect(DisplayPick.step(from: nil, by: 1, in: []) == nil)
    }

    @Test func aWindowIsOnTheDisplayThatHoldsMostOfIt() {
        let straddling = CGRect(x: 800, y: 200, width: 760, height: 92)
        #expect(DisplayPick.display(under: straddling, in: displays)?.id == "right")
        #expect(DisplayPick.display(under: straddling.offsetBy(dx: -400, dy: 0), in: displays)?.id == "main")
        #expect(DisplayPick.display(under: CGRect(x: 5000, y: 0, width: 760, height: 92), in: displays) == nil)
    }

    @Test func displaysOfOneNameAreNumberedInTheArrowsOrder() {
        var twins = displays
        twins[0].name = "Studio Display"
        twins[1].name = "Studio Display"
        #expect(
            DisplayPick.numbered(twins).map(\.name) == ["Studio Display (1)", "Studio Display (2)", "Display above"])
        #expect(DisplayPick.numbered(twins).map(\.id) == ["main", "right", "above"])
        // macOS has numbered them already.
        twins[0].name = "Studio Display (2)"
        twins[1].name = "Studio Display (1)"
        #expect(DisplayPick.numbered(twins) == twins)
    }

    /// The words are in the middle of the display, unless the toolbar is over them.
    @Test func thePlateMakesRoomForTheToolbar() {
        let display = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let size = CGSize(width: 300, height: 60)
        let middle = CGRect(x: 350, y: 370, width: 300, height: 60)
        func plate(_ toolbar: CGRect?) -> CGRect { DisplayPick.plate(size, on: display, clearOf: toolbar) }
        func toolbar(y: CGFloat) -> CGRect { CGRect(x: 120, y: y, width: 760, height: 92) }
        #expect(plate(nil) == middle)
        #expect(plate(toolbar(y: 40)) == middle)
        #expect(plate(toolbar(y: 350)) == CGRect(x: 350, y: 466, width: 300, height: 60))
        // On a low display there is no room above it.
        let low = CGRect(x: 0, y: 0, width: 1000, height: 300)
        #expect(
            DisplayPick.plate(size, on: low, clearOf: toolbar(y: 150))
                == CGRect(x: 350, y: 66, width: 300, height: 60))
    }
}

/// The display picker with the toolbar. A CI Mac has one display, so the toolbar is told of
/// a second one to its right. Runs on the macOS CI jobs, as LaunchTests does.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1)), .enabled(if: LaunchTests.isAskedFor))
struct DisplayPickerTests {
    let engine = ScreenAskTests.Engine()
    let toolbar: RecorderToolbarController
    /// Not the one that every other toolbar and picker in the process listens to.
    let notifications = NotificationCenter()
    let main: BarDisplay
    let second: BarDisplay

    init() throws {
        _ = NSApplication.shared
        let main = try #require(NSScreen.screens.first.flatMap { BarDisplay($0) })
        let second = BarDisplay(
            id: "second", name: "Second Display", frame: main.frame.offsetBy(dx: main.frame.width, dy: 0),
            visible: main.visible.offsetBy(dx: main.frame.width, dy: 0))
        (self.main, self.second) = (main, second)
        let defaults = try #require(UserDefaults(suiteName: "DisplayPickerTests-\(UUID().uuidString)"))
        toolbar = RecorderToolbarController(
            model: RecorderToolbarModel(defaults: defaults), defaults: defaults, notifications: notifications)
        toolbar.engine = engine
        toolbar.readScreen = { .allowed }
        toolbar.displays = { [main, second] }
        toolbar.show(takingFocus: false)
        // Wherever the runner's pointer rests.
        try #require(toolbar.barDisplay == main.id)
    }

    var picker: DisplayPickerController { toolbar.displayPicker }

    func press(_ code: UInt16, isRepeat: Bool = false) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: isRepeat, keyCode: code))
        try #require(picker.covers.first).view.keyDown(with: event)
    }

    @Test func pressingDisplayOutlinesTheToolbarsDisplayFirst() throws {
        toolbar.model.choose(.display)
        #expect(picker.covers.map(\.display) == [main, second])
        #expect(picker.outlined == main.id)
        #expect(picker.covers.map { $0.panel.frame } == [main.frame, second.frame])
        #expect(picker.covers[0].view.windowFrame != nil)
        #expect(picker.covers[1].view.windowFrame == nil)
        #expect(toolbar.model.canRecord == toolbar.model.hasScreenAccess)
        // Each display says what a click does, clear of the toolbar.
        let plates = picker.covers.map(\.view.plate)
        #expect(plates.allSatisfy { $0.width > 200 && $0.height > 40 })
        // On whole points, so half a point off with an odd width.
        #expect(abs(plates[1].midX - second.frame.width / 2) <= 0.5)
        let bar = try #require(picker.toolbar).offsetBy(dx: -main.frame.minX, dy: -main.frame.minY)
        #expect(!plates[0].intersects(bar))
        picker.toolbar = plates[0].offsetBy(dx: main.frame.minX, dy: main.frame.minY)
        #expect(!picker.covers[0].view.plate.intersects(plates[0]))
        #expect(picker.covers[1].view.plate == plates[1])
        toolbar.hide()
        #expect(!picker.isOpen)
    }

    @Test func aClickMovesTheToolbarThere() {
        toolbar.model.choose(.display)
        picker.covers[1].view.onMove()
        #expect(picker.outlined == second.id)
        picker.covers[1].view.onChoose()
        #expect(!picker.isOpen)
        #expect(toolbar.model.displayName == "Second Display")
        #expect(toolbar.barDisplay == second.id)
        #expect(toolbar.model.mode == .display)
        toolbar.hide()
    }

    /// The picker is gone after the first click of a double click.
    @Test func theSecondClickOfADoubleClickPressesNothingBehind() async throws {
        toolbar.model.choose(.display)
        let cover = picker.covers[1]
        let click = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: CGPoint(x: 300, y: 200), modifierFlags: [], timestamp: 0,
                windowNumber: cover.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        cover.view.mouseDown(with: click)
        #expect(!picker.isOpen)
        #expect(toolbar.barDisplay == second.id)
        let shield = try #require(ClickShield.panel)
        #expect(shield.isVisible && !shield.ignoresMouseEvents)
        #expect(shield.level > cover.panel.level)
        #expect(shield.frame.midX == second.frame.minX + 300 && shield.frame.midY == second.frame.minY + 200)
        // It lets go of the pointer when no second click can come any more.
        for _ in 0..<200 where shield.isVisible { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!shield.isVisible)
        #expect(ClickShield.panel == nil)

        // A click that chooses nothing leaves the picker there, and it takes the next one.
        let view = WindowPickerView()
        let window = AreaPickerPanel(frame: main.frame)
        window.contentView = view
        window.orderFrontRegardless()
        view.mouseDown(with: click)
        #expect(ClickShield.panel == nil)
        view.onChoose = { window.orderOut(nil) }
        view.mouseDown(with: click)
        #expect(ClickShield.panel != nil)
        toolbar.hide()
    }

    @Test func theKeysChooseToo() throws {
        toolbar.model.choose(.display, byKeyboard: true)
        // The Return that pressed Display, still held.
        try press(36, isRepeat: true)
        #expect(picker.isOpen)
        try press(124)
        #expect(picker.outlined == second.id)
        // VoiceOver's press goes to the outlined display too.
        #expect(picker.covers[1].panel.firstResponder === picker.covers[1].view)
        try press(125)
        #expect(picker.outlined == main.id)
        try press(123)
        try press(36)
        #expect(!picker.isOpen)
        #expect(toolbar.barDisplay == second.id)
        // The bar has the keyboard again.
        #expect(toolbar.model.keyFocus == .modes)
        toolbar.hide()
    }

    @Test func escChangesNothing() throws {
        toolbar.model.choose(.display)
        try press(124)
        try press(53)
        #expect(!picker.isOpen)
        #expect(toolbar.barDisplay == main.id)
        #expect(toolbar.model.displayName == main.name)
        toolbar.hide()
    }

    @Test func voiceOverReadsEachDisplayAndPressesIt() {
        toolbar.model.choose(.display, byKeyboard: true)
        let views = picker.covers.map(\.view)
        #expect(views.map { $0.accessibilityLabel() } == [main.name, "Second Display"])
        #expect(views.map { $0.isAccessibilitySelected() } == [true, false])
        #expect(views.allSatisfy { $0.accessibilityRole() == .button && $0.accessibilityHelp() == DisplayPick.hint })
        #expect(views[1].accessibilityPerformPress())
        #expect(toolbar.barDisplay == second.id)
        toolbar.hide()
    }

    @Test func anotherModeClosesIt() {
        toolbar.model.choose(.display)
        toolbar.model.stepMode(by: 1)
        #expect(!picker.isOpen)
        toolbar.hide()
    }

    @Test func recordFilmsTheDisplayInTheReadout() async throws {
        toolbar.model.countdownOn = false
        toolbar.model.choose(.display)
        picker.covers[1].view.onMove()
        toolbar.toggleRecording()
        toolbar.toggleRecording()
        for _ in 0..<100 where engine.starts == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(engine.starts == 1)
        #expect(engine.target == .display(CGMainDisplayID()))
        #expect(toolbar.model.displayName == main.name)
        #expect(!picker.isOpen)
        #expect(toolbar.barDisplay == main.id)
        toolbar.hide()
    }

    /// The readout's list: the displays, the toolbar's own checked, then the picker.
    @Test func theReadoutListsTheDisplays() throws {
        #expect(toolbar.model.sourceIsMenu)
        let menu = toolbar.displayMenu(byKeyboard: false)
        #expect(menu.items.map(\.title) == [main.name, "Second Display", "", DisplayList.pointAt])
        #expect(menu.items.map(\.state) == [.on, .off, .off, .off])

        // Choosing from it moves the toolbar, and closes a picker left open.
        toolbar.model.choose(.display)
        menu.performActionForItem(at: 1)
        #expect(!picker.isOpen)
        #expect(toolbar.barDisplay == second.id)
        #expect(toolbar.model.displayName == "Second Display")
        #expect(toolbar.displayMenu(byKeyboard: false).items.map(\.state) == [.off, .on, .off, .off])

        toolbar.displayMenu(byKeyboard: false).performActionForItem(at: 3)
        #expect(picker.isOpen)
        #expect(picker.outlined == second.id)
        toolbar.hide()
    }

    /// Record waits for macOS's answer, which can come while the list is open.
    @Test func aListLeftOpenCoversNothingOnceTheCountdownRuns() async throws {
        toolbar.model.countdownOn = true
        let menu = toolbar.displayMenu(byKeyboard: false)
        toolbar.toggleRecording()
        toolbar.toggleRecording()
        for _ in 0..<100 where toolbar.model.phase == .idle { try await Task.sleep(for: .milliseconds(20)) }
        try #require(toolbar.model.phase != .idle)
        menu.performActionForItem(at: 1)
        menu.performActionForItem(at: 3)
        toolbar.model.onPickWindow()
        toolbar.model.onPickArea()
        let listed = NSMenuItem()
        listed.representedObject = WindowChoice(id: 7, processID: 42, app: "Notes", title: "Ideas")
        toolbar.chooseListedWindow(listed)
        #expect(!toolbar.isPicking)
        #expect(toolbar.barDisplay == main.id)
        #expect(toolbar.model.window == nil)
        // Unplugging the toolbar's display ends the countdown.
        toolbar.barDisplay = "unplugged"
        notifications.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(toolbar.model.phase == .idle)
        toolbar.chooseListedWindow(listed)
        #expect(toolbar.model.window?.id == 7)
        toolbar.hide()
    }

    /// The list is there while there is something to choose, and needs no Screen Recording access.
    @Test func theListComesAndGoesWithTheOtherDisplay() {
        toolbar.model.hasScreenAccess = false
        toolbar.model.keyFocus = .modes
        toolbar.model.moveFocus(forward: true)
        #expect(toolbar.model.keyFocus == .source)
        toolbar.displays = { [main] }
        notifications.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(!toolbar.model.sourceIsMenu)
        #expect(toolbar.model.keyFocus == nil)
        // The other one comes back, now with the same name.
        let twin = BarDisplay(id: second.id, name: main.name, frame: second.frame, visible: second.visible)
        toolbar.displays = { [main, twin] }
        notifications.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(toolbar.model.sourceIsMenu)
        #expect(toolbar.model.displayName == main.name + " (1)")
        toolbar.model.mode = .area
        #expect(!toolbar.model.sourceIsMenu)
        toolbar.hide()
    }

    @Test func withOneDisplayNothingOpens() {
        toolbar.displays = { [main] }
        toolbar.model.choose(.display)
        #expect(!picker.isOpen)
        toolbar.hide()
    }
}

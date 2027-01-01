import Foundation
import Testing

@testable import ClipCutApp

@MainActor @Suite struct RecorderToolbarModelTests {
    let defaults = UserDefaults(suiteName: "RecorderToolbarModelTests-\(UUID().uuidString)")!

    @Test func opensInDisplayModeWithTheCountdownOn() {
        let model = RecorderToolbarModel(defaults: defaults)
        #expect(model.mode == .display)
        #expect(model.countdownSeconds == 3)
    }

    @Test func remembersTheLastModeAndCountdown() {
        let model = RecorderToolbarModel(defaults: defaults)
        model.mode = .area
        model.countdownOn = false
        let reopened = RecorderToolbarModel(defaults: defaults)
        #expect(reopened.mode == .area)
        #expect(reopened.countdownSeconds == nil)
    }

    @Test func desktopIconsAreRecordedUntilHidden() {
        let model = RecorderToolbarModel(defaults: defaults)
        #expect(!model.hidesDesktopIcons)
        model.hidesDesktopIcons = true
        #expect(RecorderToolbarModel(defaults: defaults).hidesDesktopIcons)
        // Read by this key when a recording starts.
        #expect(defaults.bool(forKey: RecorderToolbarModel.hidesDesktopIconsKey))
        model.hidesDesktopIcons = false
        #expect(!RecorderToolbarModel(defaults: defaults).hidesDesktopIcons)
    }

    @Test func ignoresAStoredModeItDoesNotKnow() {
        defaults.set("camera", forKey: RecorderToolbarModel.modeKey)
        #expect(RecorderToolbarModel(defaults: defaults).mode == .display)
    }

    @Test func numberKeysPickModes() {
        let model = RecorderToolbarModel(defaults: defaults)
        #expect(model.handleKey("2"))
        #expect(model.mode == .window)
        #expect(model.handleKey("3"))
        #expect(model.mode == .area)
        #expect(model.handleKey("1"))
        #expect(model.mode == .display)
        #expect(!model.handleKey("4"))
        #expect(!model.handleKey("12"))
        #expect(model.mode == .display)
    }

    @Test func pressingWindowOpensTheWindowPicker() {
        let model = RecorderToolbarModel(defaults: defaults)
        var windowPicks = 0
        var windowLists = 0
        var areaPicks = 0
        model.onPickWindow = { windowPicks += 1 }
        model.onListSource = { windowLists += 1 }
        model.onPickArea = { areaPicks += 1 }
        model.choose(.window)
        model.choose(.window)
        #expect(windowPicks == 2)
        // The key 2 can't point, so it opens the window list instead.
        #expect(model.handleKey("2"))
        #expect(windowPicks == 2)
        #expect(windowLists == 1)
        // The arrows only change the choice.
        model.stepMode(by: 1)
        model.stepMode(by: -1)
        #expect(model.mode == .window)
        #expect(windowPicks == 2)
        #expect(windowLists == 1)
        #expect(areaPicks == 0)
    }

    @Test func pressingAreaOpensThePickerEvenWhenChosen() {
        let model = RecorderToolbarModel(defaults: defaults)
        var opened = 0
        model.onPickArea = { opened += 1 }
        model.choose(.window)
        #expect(opened == 0)
        model.choose(.area)
        model.choose(.area)
        #expect(opened == 2)
        #expect(model.handleKey("3"))
        #expect(opened == 3)
        model.keyFocus = .modes
        #expect(model.handleKey(code: ToolbarKeyCode.space, characters: " ", shift: false, isRepeat: false) == .handled)
        #expect(opened == 4)
        // The arrows only change the choice.
        model.stepMode(by: 1)
        model.stepMode(by: -1)
        #expect(model.mode == .area)
        #expect(opened == 4)
    }

    @Test func reportsEachModeChangeOnce() {
        let model = RecorderToolbarModel(defaults: defaults)
        var changes: [RecordingMode] = []
        model.onModeChanged = { changes.append(model.mode) }
        model.choose(.area)
        model.choose(.area)
        model.stepMode(by: 1)
        #expect(model.handleKey("2"))
        #expect(changes == [.area, .display, .window])
    }

    @Test func arrowKeysStepThroughModesAndWrap() {
        let model = RecorderToolbarModel(defaults: defaults)
        model.stepMode(by: 1)
        #expect(model.mode == .window)
        model.stepMode(by: 1)
        model.stepMode(by: 1)
        #expect(model.mode == .display)
        model.stepMode(by: -1)
        #expect(model.mode == .area)
    }

    @Test func readoutNamesWhatWillBeRecorded() {
        let model = RecorderToolbarModel(defaults: defaults)
        model.displayName = "Built-in display"
        #expect(model.sourceReadout == "Built-in display")

        model.mode = .window
        #expect(model.sourceReadout == "No window chosen")
        model.window = WindowChoice(id: 7, processID: 100, app: "Safari", title: "Release notes")
        #expect(model.sourceReadout == "Safari, Release notes")
        model.window = WindowChoice(id: 7, processID: 100, app: "Finder", title: "")
        #expect(model.sourceReadout == "Finder")

        model.mode = .area
        #expect(model.sourceReadout == "No area chosen")
        model.area = AreaSize(width: 936, height: 536)
        #expect(model.sourceReadout == "936 × 536")
    }

    @Test func theBarDimsOverThePickerUntilThereIsAnArea() {
        let model = RecorderToolbarModel(defaults: defaults)
        model.mode = .area
        model.area = nil
        #expect(model.dimsBarWhilePicking)
        model.area = AreaSize(width: 936, height: 536)
        #expect(!model.dimsBarWhilePicking)
        // Choosing a window closes its picker, so the bar stays dimmed there.
        model.mode = .window
        model.window = WindowChoice(id: 7, processID: 100, app: "Safari", title: "Release notes")
        #expect(model.dimsBarWhilePicking)
        // A display is always chosen.
        model.mode = .display
        #expect(!model.dimsBarWhilePicking)
    }

    @Test func pressingDisplayOpensThePickerEvenWhenChosen() {
        let model = RecorderToolbarModel(defaults: defaults)
        var opened: [Bool] = []
        model.onPickDisplay = { opened.append($0) }
        model.choose(.display)
        #expect(model.handleKey("1"))
        #expect(opened == [false, true])
        // The arrows only change the choice.
        model.stepMode(by: 1)
        model.stepMode(by: -1)
        #expect(model.mode == .display)
        #expect(opened.count == 2)
    }

    @Test func recordWaitsUntilThereIsSomethingToFilm() {
        let model = RecorderToolbarModel(defaults: defaults)
        model.displayName = "Built-in display"
        #expect(model.canRecord)
        model.mode = .window
        #expect(!model.canRecord)
        model.window = WindowChoice(id: 7, processID: 100, app: "Safari", title: "Release notes")
        #expect(model.canRecord)
        model.mode = .area
        #expect(!model.canRecord)
        model.area = AreaSize(width: 936, height: 536)
        #expect(model.canRecord)
    }

    @Test func recordLabelSaysWhenACountdownRuns() {
        let model = RecorderToolbarModel(defaults: defaults)
        #expect(model.recordAccessibilityLabel == "Record, starts a 3 second countdown")
        model.countdownOn = false
        #expect(model.recordAccessibilityLabel == "Record")
    }

    @Test func modesHaveTheirSpecNamesAndKeys() {
        #expect(RecordingMode.allCases.map(\.title) == ["Display", "Window", "Area"])
        #expect(RecordingMode.allCases.map(\.key) == ["1", "2", "3"])
    }

    @Test func theFirstRecordPressSaysWhatMacOSWillAskAndLaterOnesDoNot() {
        let model = RecorderToolbarModel(defaults: defaults)
        #expect(!model.mayReadScreen())
        #expect(model.status.shown == .screenAsk)
        #expect(!model.screenAskSeen)
        // The next press goes ahead; the sentence loses its button and stays for the answer.
        #expect(model.mayReadScreen())
        #expect(model.status.shown == .screenAsking)
        model.status.dropScreenAsk()
        #expect(model.mayReadScreen())
        #expect(model.status.shown == nil)
        // Once per Mac, not per launch.
        let reopened = RecorderToolbarModel(defaults: defaults)
        #expect(reopened.mayReadScreen())
        #expect(reopened.status.shown == nil)
    }

    @Test func aSentenceThatWentBeforeContinueShowsAgain() {
        let model = RecorderToolbarModel(defaults: defaults)
        #expect(!model.mayReadScreen())
        model.status.dropScreenAsk()
        #expect(!model.mayReadScreen())
        #expect(model.status.shown == .screenAsk)
        #expect(!RecorderToolbarModel(defaults: defaults).screenAskSeen)
    }

    @Test func tabReachesContinueAfterRecord() {
        let model = RecorderToolbarModel(defaults: defaults)
        model.displayName = "Built-in display"
        _ = model.mayReadScreen()
        #expect(model.tabParts == [.close, .settings, .modes, .record, .statusButton])
        _ = model.mayReadScreen()
        #expect(model.tabParts == [.close, .settings, .modes, .record])
    }
}

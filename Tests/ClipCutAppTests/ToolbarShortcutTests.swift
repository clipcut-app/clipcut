import Foundation
import Testing

@testable import ClipCutApp

@Suite struct ToolbarShortcutTests {
    @Test func showHideIsShiftCommandOne() {
        #expect(ToolbarShortcut.toggleToolbar.label == "⇧⌘1")
    }

    @Test func recordStopIsShiftCommandTwoAsTheStripShows() {
        #expect(ToolbarShortcut.toggleRecording.label == "⇧⌘2")
        #expect(ToolbarShortcut.toggleRecording.label == RecordingShortcut.label)
    }

    @Test func leavesTheScreenshotKeysAlone() {
        for shortcut in ToolbarShortcut.allCases {
            #expect(!ToolbarShortcut.reservedNumbers.contains(shortcut.number), "\(shortcut)")
        }
    }

    @Test func idsAreUnique() {
        let ids = ToolbarShortcut.allCases.map(\.rawValue)
        #expect(Set(ids).count == ids.count)
    }

    @MainActor func model() -> RecorderToolbarModel {
        let name = "ToolbarShortcutTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let model = RecorderToolbarModel(defaults: defaults)
        model.displayName = "Built-in Display"
        return model
    }

    @MainActor func press(
        _ model: RecorderToolbarModel, _ code: UInt16, _ characters: String = "", shift: Bool = false,
        isRepeat: Bool = false
    ) -> ToolbarKeyResult {
        model.handleKey(code: code, characters: characters, shift: shift, isRepeat: isRepeat)
    }

    @Test @MainActor func tabStopsAtCloseSettingsTheModesAndRecord() {
        let model = model()
        #expect(press(model, ToolbarKeyCode.tab) == .handled)
        #expect(model.keyFocus == .close)
        _ = press(model, ToolbarKeyCode.tab)
        #expect(model.keyFocus == .settings)
        #expect(press(model, ToolbarKeyCode.space) == .press(.settings))
        #expect(press(model, ToolbarKeyCode.right) == .ignored)
        _ = press(model, ToolbarKeyCode.tab)
        #expect(model.keyFocus == .modes)
        _ = press(model, ToolbarKeyCode.tab)
        #expect(model.keyFocus == .record)
        _ = press(model, ToolbarKeyCode.tab)
        #expect(model.keyFocus == .close)
        _ = press(model, ToolbarKeyCode.tab, shift: true)
        #expect(model.keyFocus == .record)
    }

    @Test @MainActor func tabSkipsRecordWhileItIsOff() {
        let model = model()
        model.mode = .area
        model.keyFocus = .modes
        _ = press(model, ToolbarKeyCode.tab)
        #expect(model.keyFocus == .close)
    }

    @Test @MainActor func arrowsStepAndWrapWithNoFocus() {
        let model = model()
        model.mode = .display
        #expect(press(model, ToolbarKeyCode.left) == .handled)
        #expect(model.mode == .area)
        _ = press(model, ToolbarKeyCode.right)
        _ = press(model, ToolbarKeyCode.right)
        #expect(model.mode == .window)
    }

    @Test @MainActor func arrowsLeaveTheModeAloneWhileCloseHasFocus() {
        let model = model()
        model.mode = .display
        model.keyFocus = .close
        #expect(press(model, ToolbarKeyCode.right) == .ignored)
        #expect(model.mode == .display)
    }

    @Test @MainActor func spaceAndReturnPressTheFocusedPartOnce() {
        let model = model()
        #expect(press(model, ToolbarKeyCode.space) == .ignored)
        model.keyFocus = .record
        #expect(press(model, ToolbarKeyCode.returnKey) == .press(.record))
        #expect(press(model, ToolbarKeyCode.returnKey, isRepeat: true) == .handled)
        model.keyFocus = .close
        #expect(press(model, ToolbarKeyCode.space) == .press(.close))
        // Record is off with no area chosen, so it is no longer a part Return can press.
        model.mode = .area
        model.keyFocus = .record
        #expect(press(model, ToolbarKeyCode.enter) == .ignored)
    }

    @Test @MainActor func whileRecordingTabMovesThroughStopDiscardAndHide() {
        let model = model()
        model.keyFocus = .modes
        model.phase = .recording
        #expect(model.keyFocus == nil)
        _ = press(model, ToolbarKeyCode.tab)
        #expect(model.keyFocus == .stop)
        _ = press(model, ToolbarKeyCode.tab)
        #expect(model.keyFocus == .discard)
        #expect(press(model, ToolbarKeyCode.space) == .press(.discard))
        _ = press(model, ToolbarKeyCode.tab)
        #expect(model.keyFocus == .hide)
        #expect(press(model, ToolbarKeyCode.space) == .press(.hide))
        // Hide is not there while the strip names a folder that is away.
        model.folderNotice = FolderNotice(text: "", sentence: "", skipped: nil)
        #expect(model.tabParts == [.stop, .discard])
        model.folderNotice = nil
        _ = press(model, ToolbarKeyCode.tab)
        #expect(model.keyFocus == .stop)
        // Mode keys and arrows do nothing on the strip.
        #expect(press(model, 0, "3") == .ignored)
        #expect(press(model, ToolbarKeyCode.left) == .ignored)
        #expect(model.mode == .display)
    }

    @Test @MainActor func theConfirmRowOpensWithKeepFocused() {
        let model = model()
        model.phase = .recording
        model.keyFocus = .discard
        model.phase = .confirmingDiscard
        #expect(model.keyFocus == .keep)
        #expect(press(model, ToolbarKeyCode.returnKey) == .press(.keep))
        _ = press(model, ToolbarKeyCode.tab)
        #expect(press(model, ToolbarKeyCode.returnKey) == .press(.confirmDiscard))
        model.phase = .recording
        #expect(model.keyFocus == nil)
    }

    @Test @MainActor func theToolbarIsInertFromTheCountdownUntilCaptureRuns() {
        let model = model()
        for phase: RecordingFlow.Phase in [.countdown(2), .flash, .starting] {
            model.phase = phase
            #expect(model.tabParts.isEmpty)
            #expect(press(model, 0, "2") == .ignored)
            #expect(press(model, ToolbarKeyCode.right) == .ignored)
            #expect(model.mode == .display)
        }
        #expect(press(model, ToolbarKeyCode.tab) == .handled)
        #expect(model.keyFocus == nil)
    }

    @Test @MainActor func numberKeysPickModes() {
        let model = model()
        #expect(press(model, 20, "3") == .handled)
        #expect(model.mode == .area)
        #expect(press(model, 0, "a") == .ignored)
    }

    @Test @MainActor func inWindowModeTheReadoutIsATabStopThatOpensTheList() {
        let model = model()
        var listed = 0
        var picked = 0
        model.onListSource = { listed += 1 }
        model.onPickWindow = { picked += 1 }
        model.mode = .window
        model.window = WindowChoice(id: 7, processID: 100, app: "Safari", title: "Release notes")
        #expect(model.tabParts == [.close, .settings, .modes, .source, .record])
        model.keyFocus = .source
        #expect(press(model, ToolbarKeyCode.space) == .press(.source))
        // Leaving Window mode takes the readout's stop away, and its focus box with it.
        model.mode = .display
        #expect(model.tabParts == [.close, .settings, .modes, .record])
        #expect(model.keyFocus == nil)
        #expect(listed == 0 && picked == 0)
    }

    @Test @MainActor func choosingWindowFromTheKeyboardOpensTheListAndAClickThePicker() {
        let model = model()
        var listed = 0
        var picked = 0
        model.onListSource = { listed += 1 }
        model.onPickWindow = { picked += 1 }
        model.keyFocus = .modes
        model.stepMode(by: 1)
        #expect(model.mode == .window)
        _ = press(model, ToolbarKeyCode.returnKey)
        #expect((listed, picked) == (1, 0))
        _ = press(model, 19, "2")
        #expect((listed, picked) == (2, 0))
        model.choose(.window)
        #expect((listed, picked) == (2, 1))
    }

    @Test @MainActor func withoutScreenRecordingAccessTheReadoutIsNoList() {
        let model = model()
        var listed = 0
        var picked = 0
        model.onListSource = { listed += 1 }
        model.onPickWindow = { picked += 1 }
        model.mode = .window
        model.keyFocus = .source
        model.hasScreenAccess = false
        #expect(!model.sourceIsMenu)
        #expect(model.keyFocus == nil)
        #expect(!model.tabParts.contains(.source))
        _ = press(model, 19, "2")
        #expect((listed, picked) == (0, 1))
    }

    @Test @MainActor func theStatusButtonIsATabStopAfterRecord() {
        let model = model()
        model.hasScreenAccess = false
        model.status.set(.permissionNeeded)
        #expect(!model.canRecord)
        #expect(model.tabParts == [.close, .settings, .modes, .statusButton])
        model.keyFocus = .statusButton
        #expect(press(model, ToolbarKeyCode.space) == .press(.statusButton))
        model.status.clear { $0 == .permissionNeeded }
        #expect(model.keyFocus == nil)
    }
}

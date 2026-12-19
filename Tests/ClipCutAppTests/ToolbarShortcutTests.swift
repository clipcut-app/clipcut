import Foundation
import Testing

@testable import ClipCutApp

@Suite struct ToolbarShortcutTests {
    @Test func showHideIsShiftCommandOne() {
        #expect(ToolbarShortcut.toggleToolbar.label == "⇧⌘1")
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

    @Test @MainActor func tabStopsAtCloseTheModesAndRecord() {
        let model = model()
        #expect(press(model, ToolbarKeyCode.tab) == .handled)
        #expect(model.keyFocus == .close)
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
        model.mode = .window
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
        model.mode = .area
        model.keyFocus = .record
        #expect(press(model, ToolbarKeyCode.enter) == .handled)
    }

    @Test @MainActor func numberKeysPickModes() {
        let model = model()
        #expect(press(model, 20, "3") == .handled)
        #expect(model.mode == .area)
        #expect(press(model, 0, "a") == .ignored)
    }
}

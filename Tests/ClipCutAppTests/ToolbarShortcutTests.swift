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
}

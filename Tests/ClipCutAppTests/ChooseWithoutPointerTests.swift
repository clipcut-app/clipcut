import AppKit
import Foundation
import SwiftUI
import Testing

@testable import ClipCutApp

/// Choosing a mode and a first area with VoiceOver or the keyboard alone.
@MainActor @Suite struct ChooseWithoutPointerTests {
    func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: isRepeat, keyCode: code))
    }

    func picker(area: CGRect? = nil) -> AreaPickerView {
        AreaPickerView(
            selection: AreaSelection(displaySize: CGSize(width: 1600, height: 900), area: area, windows: []), scale: 2)
    }

    let middle = CGRect(x: 400, y: 225, width: 800, height: 450)

    @Test(arguments: [NSEvent.ModifierFlags(), .shift, .option, [.shift, .option]])
    func anArrowKeyMakesTheFirstArea(_ flags: NSEvent.ModifierFlags) throws {
        let picker = picker()
        picker.keyDown(with: try key(124, flags))
        #expect(picker.selection.area == middle)
        // Held down, it is still the press that made the area.
        picker.keyDown(with: try key(124, flags, isRepeat: true))
        #expect(picker.selection.area == middle)
    }

    @Test func theNextPressMovesOrSizesIt() throws {
        let picker = picker()
        picker.keyDown(with: try key(124))
        picker.keyDown(with: try key(124))
        #expect(picker.selection.area?.minX == 401)
        picker.keyDown(with: try key(124, isRepeat: true))
        #expect(picker.selection.area?.minX == 402)
        picker.keyDown(with: try key(124, [.shift, .option]))
        #expect(picker.selection.area?.width == 810)
        picker.keyDown(with: try key(124, .option))
        #expect(picker.selection.area?.width == 811)
    }

    @Test func voiceOversPressMakesTheFirstAreaOnly() {
        let empty = picker()
        var told: CGRect?
        empty.onAreaChange = { told = $0 }
        #expect(empty.accessibilityPerformPress())
        #expect(empty.selection.area == middle)
        #expect(told == middle)
        #expect(
            empty.accessibilityValue() as? String == "800 by 450 points, 400 from the left, 225 from the top")
        #expect(!empty.accessibilityPerformPress())
        #expect(empty.selection.area == middle)
    }

    /// The radio buttons VoiceOver finds on the toolbar, in order.
    func radioButtons(in element: Any) -> [NSAccessibilityProtocol] {
        guard let element = element as? NSAccessibilityProtocol else { return [] }
        if element.accessibilityRole() == .radioButton { return [element] }
        return (element.accessibilityChildren() ?? []).flatMap(radioButtons)
    }

    @Test func aModeChosenWithVoiceOverOpensWhatAKeyOpens() throws {
        let defaults = try #require(UserDefaults(suiteName: "ChooseWithoutPointerTests-\(UUID().uuidString)"))
        let model = RecorderToolbarModel(defaults: defaults)
        var opened: [String] = []
        model.onPickArea = { opened.append("area picker") }
        model.onPickWindow = { opened.append("window picker") }
        model.onListWindows = { opened.append("window list") }
        let host = NSHostingView(rootView: ModeSwitch(model: model))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 288, height: 92), styleMask: .borderless, backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let modes = radioButtons(in: host)
        try #require(modes.count == 3)
        #expect(modes[2].accessibilityPerformPress())
        #expect(model.mode == .area)
        #expect(modes[1].accessibilityPerformPress())
        #expect(model.mode == .window)
        // Also the one already chosen.
        #expect(modes[1].accessibilityPerformPress())
        #expect(opened == ["area picker", "window list", "window list"])
    }
}

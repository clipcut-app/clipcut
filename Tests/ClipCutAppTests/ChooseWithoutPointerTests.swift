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

    @Test func aModeChosenWithVoiceOverOpensWhatAKeyOpens() throws {
        let defaults = try #require(UserDefaults(suiteName: "ChooseWithoutPointerTests-\(UUID().uuidString)"))
        let model = RecorderToolbarModel(defaults: defaults)
        var opened: [String] = []
        model.onPickArea = { opened.append("area picker") }
        model.onPickWindow = { opened.append("window picker") }
        model.onListSource = { opened.append("window list") }
        let choice = ModeSwitch.spokenChoice(for: model)
        choice.wrappedValue = .area
        #expect(model.mode == .area)
        choice.wrappedValue = .window
        #expect(choice.wrappedValue == .window)
        // Also the one already chosen.
        choice.wrappedValue = .window
        #expect(opened == ["area picker", "window list", "window list"])
        // Nothing changes from the countdown on.
        for phase in [RecordingFlow.Phase.countdown(3), .starting, .recording] {
            model.phase = phase
            choice.wrappedValue = .area
        }
        #expect(model.mode == .window)
        #expect(opened.count == 3)
    }
}

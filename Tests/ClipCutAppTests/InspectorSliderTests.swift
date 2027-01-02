import ClipCutCore
import Testing

@testable import ClipCutApp

@Suite struct InspectorSliderTests {
    /// The inspector's width inside its margins.
    let width = 272.0
    let project = Project(
        recording: Recording(video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080),
        duration: .milliseconds(1_000))

    @Test func theDefaultsAreANewProjectsOwn() {
        for slider in InspectorSlider.allCases {
            let stored = slider.stored(in: project)
            #expect(slider.value(ofStored: stored) == slider.standard)
            #expect(slider.stored(ofValue: slider.standard) == stored)
        }
    }

    @Test func everyPixelComesBackAsItselfAndIsAllowed() throws {
        for slider in [InspectorSlider.padding, .corners] {
            for pixels in 0...Int(slider.range.upperBound) {
                let stored = slider.stored(ofValue: Double(pixels))
                #expect(slider.value(ofStored: stored) == Double(pixels))
                let edited = try project.applying(slider.command(stored: stored))
                #expect(slider.stored(in: edited) == stored)
            }
        }
    }

    @Test func sizesFromAnOlderProjectShowAsWholePixels() {
        #expect(InspectorSlider.corners.value(ofStored: 7.56 / 450) == 8)
        #expect(InspectorSlider.padding.text(InspectorSlider.padding.value(ofStored: 0.08)) == "36 px")
    }

    @Test func theThumbSnapsToTheDefaultWithinThreePoints() {
        let padding = InspectorSlider.padding
        let tick = 12.0 / 64 * width
        #expect(padding.value(atX: tick - 2.9, width: width) == 12)
        #expect(padding.value(atX: tick + 2.9, width: width) == 12)
        #expect(padding.value(atX: tick + 3.1, width: width) == 13)
        #expect(padding.value(atX: tick - 3.1, width: width) == 11)
    }

    @Test func aPlaceOnTheRulerIsTheNearestStepInsideTheRange() {
        let size = InspectorSlider.cursorSize
        #expect(size.value(atX: width / 2, width: width) == 2)
        #expect(size.value(atX: width / 2 + 16, width: width) == 2)
        #expect(size.value(atX: width / 2 + 18, width: width) == 2.25)
        #expect(size.value(atX: -40, width: width) == 1)
        #expect(size.value(atX: width + 40, width: width) == 3)
        #expect(size.value(atX: 10, width: 0) == 1)
        #expect(size.value(atX: .nan, width: width) == 1)
    }

    @Test func theLevelsRulerStartsAtOneAndItsThumbStopsJustAfter() {
        let level = InspectorSlider.level
        #expect(level.value(atX: 0, width: width) == 1.1)
        #expect(level.fraction(of: 1.1) > 0.03)
        #expect(level.fraction(of: 4) == 1)
        #expect(level.value(atX: width, width: width) == 4)
        // The default's tick is a fifth of the way along.
        #expect(level.value(atX: 0.2 * width + 2.9, width: width) == 1.6)
        // Each tenth is the number it is written as.
        for tenths in 11...40 {
            let value = Double(tenths) / 10
            #expect(level.value(atX: level.fraction(of: value) * width, width: width) == value)
            #expect(level.value(typed: "\(value)×") == value)
        }
        #expect(level.value(1.6, movedBy: 1) == 1.7)
        #expect(level.value(1.6, movedBy: -10) == 1.1)
        #expect(level.value(typed: "9") == 4)
        #expect(level.value(typed: "1") == 1.1)
        #expect(level.text(1.6) == "1.6×")
        #expect(level.spoken(2) == "2 times")
    }

    @Test func aSizeBeyondTheRangeIsShownAsItIsWithTheThumbAtTheEnd() {
        let size = InspectorSlider.cursorSize
        #expect(size.text(size.value(ofStored: 0.5)) == "0.5×")
        #expect(size.fraction(of: 0.5) == 0)
        #expect(size.text(size.value(ofStored: 4)) == "4×")
        #expect(size.fraction(of: 4) == 1)
        let padding = InspectorSlider.padding
        #expect(padding.text(padding.value(ofStored: 90 / Style.referenceSize)) == "90 px")
        #expect(padding.fraction(of: 90) == 1)
    }

    @Test func stepsStayOnTheGridAndInsideTheRange() {
        let size = InspectorSlider.cursorSize
        #expect(size.value(1, movedBy: 1) == 1.25)
        #expect(size.value(1.1, movedBy: 1) == 1.25)
        #expect(size.value(1.1, movedBy: -1) == 1)
        #expect(size.value(1, movedBy: 10) == 3)
        // From beyond the range, the first step stops at its end.
        #expect(size.value(0.5, movedBy: 1) == 1)
        #expect(size.value(0.9, movedBy: 1) == 1)
        #expect(size.value(4, movedBy: -1) == 3)
        #expect(size.value(3.1, movedBy: -1) == 3)
        #expect(size.value(4, movedBy: -3) == 2.5)
        // More never makes it less, nor less more.
        #expect(size.value(4, movedBy: 1) == 4)
        #expect(size.value(0.5, movedBy: -1) == 0.5)
        let padding = InspectorSlider.padding
        #expect(padding.value(12, movedBy: 10) == 22)
        #expect(padding.value(4, movedBy: -10) == 0)
        for pixels in 1...63 {
            #expect(padding.value(Double(pixels), movedBy: 1) == Double(pixels + 1))
            #expect(padding.value(Double(pixels), movedBy: -1) == Double(pixels - 1))
        }
    }

    @Test func typedValuesTakeTheUnitAndGoToTheNearestStep() {
        let padding = InspectorSlider.padding
        #expect(padding.value(typed: "40") == 40)
        #expect(padding.value(typed: " 40 PX ") == 40)
        #expect(padding.value(typed: "39.6") == 40)
        #expect(padding.value(typed: "500") == 64)
        #expect(padding.value(typed: "-3") == 0)
        let size = InspectorSlider.cursorSize
        #expect(size.value(typed: "1,5") == 1.5)
        #expect(size.value(typed: "2x") == 2)
        #expect(size.value(typed: "2.3×") == 2.25)
        for text in ["", "px", "wide", "inf", "nan", "0x10", "1e2", "1.2.3", "٤"] {
            #expect(padding.value(typed: text) == nil, "\(text)")
        }
    }

    @Test func valuesReadWithTheirUnit() {
        #expect(InspectorSlider.padding.text(56) == "56 px")
        #expect(InspectorSlider.padding.spoken(56) == "56 pixels")
        #expect(InspectorSlider.corners.spoken(1) == "1 pixel")
        #expect(InspectorSlider.cursorSize.text(1) == "1×")
        #expect(InspectorSlider.cursorSize.text(1.25) == "1.25×")
        #expect(InspectorSlider.cursorSize.spoken(1.5) == "1.5 times")
    }
}

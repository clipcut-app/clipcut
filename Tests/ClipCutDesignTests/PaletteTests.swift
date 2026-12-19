import Testing

@testable import ClipCutDesign

@Suite struct PaletteTests {
    // The steps text and controls sit on. bench-500 and up are rules, perforations and
    // edges, never a ground for text or a control.
    let grounds = [Palette.bench000, Palette.bench100, Palette.bench200, Palette.bench300, Palette.bench400]

    @Test func readsHexValues() {
        let marker = DesignColor(hex: 0xF4C430)
        #expect(marker.red == 0xF4)
        #expect(marker.green == 0xC4)
        #expect(marker.blue == 0x30)
        #expect(marker.hex == 0xF4C430)
    }

    @Test func contrastMatchesTheWCAGFormula() {
        let black = DesignColor(hex: 0x000000)
        let white = DesignColor(hex: 0xFFFFFF)
        #expect(abs(black.contrast(with: white) - 21) < 0.001)
        #expect(white.contrast(with: black) == black.contrast(with: white))
        #expect(white.contrast(with: white) == 1)
    }

    @Test func textHoldsAAOnEveryGround() {
        for ground in grounds {
            for ink in [Palette.text, Palette.textSecondary, Palette.textMuted, Palette.splice] {
                #expect(ink.contrast(with: ground) >= 4.5, "\(ink) on \(ground)")
            }
        }
    }

    @Test func toolbarLabelsHoldTheSpecContrast() {
        // The toolbar spec: every label 6.6:1 or better on bench-300.
        for ink in [Palette.text, Palette.textSecondary, Palette.textMuted] {
            #expect(ink.contrast(with: Palette.bench300) >= 6.6, "\(ink)")
        }
    }

    @Test func inkOnFillsHoldsAA() {
        #expect(Palette.spliceInk.contrast(with: Palette.splice) >= 4.5)
        #expect(Palette.markerInk.contrast(with: Palette.marker) >= 4.5)
        #expect(Palette.bench100.contrast(with: Palette.acetate800) >= 4.5)
    }

    @Test func controlEdgesAndFocusHoldNonTextContrast() {
        for ground in grounds {
            #expect(Palette.border.contrast(with: ground) >= 3, "border on \(ground)")
            #expect(Palette.focus.contrast(with: ground) >= 11.5, "focus on \(ground)")
            #expect(Palette.marker.contrast(with: ground) >= 3, "marker on \(ground)")
        }
    }

    @Test func aliasesPointAtTheirSteps() {
        #expect(Palette.text == Palette.acetate800)
        #expect(Palette.textSecondary == Palette.acetate600)
        #expect(Palette.textMuted == Palette.acetate400)
        #expect(Palette.border == Palette.bench700)
        #expect(Palette.divider == Palette.bench600)
        #expect(Palette.focus == Palette.acetate800)
        #expect(Palette.selection == Palette.marker)
        #expect(Palette.record == Palette.splice)
    }
}

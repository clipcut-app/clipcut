import AppKit
import ClipCutDesign
import SwiftUI
import Testing

@testable import ClipCutApp

@Suite struct FontFaceTests {
    @Test func usesTheDesignFacesWhenTheyAreThere() {
        #expect(FontFace.resolve(.sans, isAvailable: { _ in true }) == .named("Schibsted Grotesk"))
        #expect(FontFace.resolve(.mono, isAvailable: { _ in true }) == .named("Martian Mono"))
    }

    @Test func fallsBackToAFixedPitchFaceForNumbers() {
        #expect(FontFace.resolve(.mono, isAvailable: { _ in false }) == .system(.monospaced))
        #expect(FontFace.resolve(.sans, isAvailable: { _ in false }) == .system(.default))
        // The system face the mono fallback stands for keeps digits a fixed width.
        #expect(NSFont.monospacedSystemFont(ofSize: Typography.timecode.size, weight: .semibold).isFixedPitch)
    }

    @Test func mapsCSSWeights() {
        #expect(Font.Weight(cssWeight: 400) == .regular)
        #expect(Font.Weight(cssWeight: 500) == .medium)
        #expect(Font.Weight(cssWeight: 600) == .semibold)
        #expect(Font.Weight(cssWeight: 700) == .bold)
        #expect(Font.Weight(cssWeight: 900) == .black)
    }
}

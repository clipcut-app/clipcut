import AppKit
import ClipCutDesign
import Foundation
import SwiftUI
import Testing

@testable import ClipCutApp

/// Increase Contrast makes hairlines wider and draws borders and dividers lighter. Nothing
/// moves, and without it nothing changes.
@MainActor @Suite struct IncreaseContrastTests {
    func draw(_ view: some View, _ contrast: ColorSchemeContrast) throws -> Picture {
        // The public value can only be read; this is the one behind it.
        try Picture(of: view.environment(\._colorSchemeContrast, contrast))
    }

    @Test func aControlsEdgeGetsLighterAndWider() throws {
        let box = EdgeBox().frame(width: 40, height: 20).background(Color(Palette.bench300))
        let usual = try draw(box, .standard)
        #expect(usual.count(Palette.border) == 2 * 40 + 2 * 18)
        #expect(usual.count(Palette.bench300) == 38 * 18)
        let increased = try draw(box, .increased)
        #expect(increased.count(Palette.acetate400) == 2 * 40 + 2 * 18)
        // Half a point more on each side, so the next pixel in is a blend.
        #expect(increased.count(Palette.bench300) == 36 * 16)
    }

    @Test func aRuleTakesTheSameRoomInTheRow() throws {
        let row = HStack(spacing: 0) {
            GroupRule(height: 44)
            Color(Palette.bench300).frame(width: 9, height: 44)
        }
        let usual = try draw(row, .standard)
        let increased = try draw(row, .increased)
        #expect(usual.count(Palette.divider) == 44)
        #expect(increased.count(Palette.divider) == 0)
        #expect(increased.count(Palette.acetate400) == 44)
        #expect((usual.width, usual.height) == (10, 44))
        #expect((increased.width, increased.height) == (10, 44))
    }

    @Test func theStripTheSentenceAndTheCountdownFollowIt() throws {
        let strip = RecordingStripView(
            model: RecordingStripLayoutTests.model(.confirming), actions: StripActions(), onMoved: {})
        try check(strip.background(Color(Palette.bench300)), atLeast: 200)
        let left = URL(filePath: "/tmp/Left.clipcut")
        let slip = StatusSlipView(
            model: RecorderToolbarModel(), message: .discardFailed(left, moved: false), onButton: {})
        try check(slip.fixedSize(), atLeast: 500)
        // Two frames of the three are not the current one.
        try check(CountdownView(current: 3), atLeast: 2 * 4 * 2 * 54 - 20)
    }

    private func check(_ view: some View, atLeast more: Int) throws {
        let usual = try draw(view, .standard)
        let increased = try draw(view, .increased)
        #expect((usual.width, usual.height) == (increased.width, increased.height))
        let gained = increased.count(Palette.acetate400) - usual.count(Palette.acetate400)
        #expect(gained >= more, "\(gained) lighter pixels")
    }

    /// What macOS does to a window when the setting changes while it shows.
    @Test func aWindowFollowsTheSettingAtOnce() throws {
        final class Seen { var contrast: ColorSchemeContrast? }
        struct Probe: View {
            let seen: Seen
            @Environment(\.colorSchemeContrast) private var contrast
            var body: some View {
                seen.contrast = contrast
                return EdgeBox()
            }
        }
        let seen = Seen()
        let host = NSHostingView(rootView: Probe(seen: seen))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 40, height: 20), styleMask: .borderless, backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        for (name, contrast) in [
            (NSAppearance.Name.darkAqua, ColorSchemeContrast.standard),
            (.accessibilityHighContrastDarkAqua, .increased), (.darkAqua, .standard),
        ] {
            window.appearance = NSAppearance(named: name)
            host.layoutSubtreeIfNeeded()
            #expect(seen.contrast == contrast, "\(name.rawValue)")
        }
    }
}

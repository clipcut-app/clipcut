import AppKit
import ClipCutCore
import ClipCutDesign
import CoreText
import SwiftUI
import Testing

@testable import ClipCutApp

/// Draws the inspector off screen and looks for its parts by their colours, in each state
/// it has.
@MainActor @Suite struct InspectorDrawingTests {
    func draw(_ inspector: InspectorModel) throws -> Picture {
        try Picture(of: InspectorView(inspector: inspector).frame(width: EditorView.inspectorWidth))
    }

    /// A thumb is 10 × 22 pt. The box round a swatch is 2.5 pt wide and about 48 pt square.
    let thumb = 220
    let box = 350

    @Test func aNewRecordingShowsSixSwatchesOneBoxAndThreeThumbs() throws {
        let picture = try draw(InspectorModelTests().makeInspector())
        #expect(picture.width == 320)
        for swatch in BackgroundSwatch.allCases {
            let color = swatch.color
            let hex = UInt32(color.red) << 16 | UInt32(color.green) << 8 | UInt32(color.blue)
            #expect(picture.count(DesignColor(hex: hex)) > 1000, "\(swatch.name)")
        }
        #expect(picture.count(Palette.marker) > 3 * thumb - 60 + box)
    }

    @Test func theRulersLinesAreAsClearAsAControlsEdge() throws {
        // Rows with a long run of the colour. An outline of a thumb or a text in it is short.
        func lines(_ picture: Picture) -> Int {
            (0..<picture.height).count { y in
                (0..<picture.width).count { picture.pixel($0, y, Palette.border).isColour } > 140
            }
        }
        // Each is 2 pt thick, and past its thumb 216 pt long for Padding, 187 for Corners
        // and 272 for Size, which goes back to the ticks' colour when it is off.
        let on = try lines(draw(InspectorModelTests().makeInspector()))
        let off = try lines(draw(InspectorModelTests().makeInspector(events: nil)))
        #expect(on >= 6)
        #expect(on - off == 2)
    }

    @Test func aBackgroundFromOutsideTheAppHasNoBox() throws {
        let style = Style(background: .solid(RGBAColor(red: 1, green: 2, blue: 3)))
        let marker = try draw(InspectorModelTests().makeInspector(style: style)).count(Palette.marker)
        #expect(marker > 3 * thumb - 60)
        #expect(marker < 3 * thumb + 60)
    }

    @Test func withoutPointerDataTheCursorsThumbLosesItsFill() throws {
        let with = try draw(InspectorModelTests().makeInspector())
        let without = try draw(InspectorModelTests().makeInspector(events: nil))
        #expect(with.count(Palette.marker) - without.count(Palette.marker) > thumb - 40)
        // The line that says why.
        #expect(without.height > with.height)
    }

    @Test func aThumbIsDrawnWholeAtEitherEnd() throws {
        let start = Style(padding: 0, cornerRadius: 0)
        let end = Style(padding: 64 / Style.referenceSize, cornerRadius: 32 / Style.referenceSize)
        let atStart = try draw(InspectorModelTests().makeInspector(style: start)).count(Palette.marker)
        let atEnd = try draw(InspectorModelTests().makeInspector(style: end)).count(Palette.marker)
        #expect(abs(atStart - atEnd) < 40)
        #expect(atStart > 3 * thumb - 60 + box)
    }

    @Test func zoomOnFillsTheOtherSideOfItsSwitchAndMovesNothing() throws {
        let zooms = [InspectorModelTests().zoom(1, 2_000, 4_000)]
        let off = try draw(InspectorModelTests().makeInspector(zooms: zooms))
        let on = try draw(InspectorModelTests().makeInspector(zooms: zooms, isZoomOn: true))
        // On is the right half, 44 × 30 pt, against the inspector's right padding.
        let right = off.width - Int(Spacing.s6) - 44
        #expect(on.count(Palette.acetate800, from: right) - off.count(Palette.acetate800, from: right) > 1000)
        // The line that counts the zooms had its place already.
        #expect(on.height == off.height)
    }

    @Test func everySectionFitsTheSmallestWindow() throws {
        let room = EditorWindowController.minimumSize.height - EditorView.headerHeight - EditorView.timelineHeight
        let counted = try InspectorModelTests().makeInspector(
            zooms: [InspectorModelTests().zoom(1, 2_000, 4_000)], isZoomOn: true)
        // Its sentence takes two lines.
        let noClicks = try InspectorModelTests().makeInspector(isZoomOn: true)
        noClicks.editor.pointerDataRead(isEmpty: false, hasClicks: false)
        let noPointer = try InspectorModelTests().makeInspector(events: nil)
        for inspector in [counted, noClicks, noPointer] {
            #expect(try Double(draw(inspector).height) <= room)
        }
    }

    @Test func aZoomsSettingsFitTheSmallestWindow() throws {
        let timeline = try TimelineZoomTests().makeTimeline(
            zooms: [TimelineZoomTests().clickZoom(1, 5, 8, scale: 2), TimelineZoomTests().clickZoom(2, 20, 22)])
        timeline.selectZoom("zoom-1")
        func draw() throws -> Picture {
            let view = ZoomSettingsView(
                inspector: InspectorModel(editor: timeline.editor, timeline: timeline), timeline: timeline,
                previewZoom: PreviewZoomModel(editor: timeline.editor))
            return try Picture(
                of: view.frame(width: EditorView.inspectorWidth).fixedSize(horizontal: false, vertical: true))
        }
        let picture = try draw()
        // What the header and the timeline leave of 760 pt.
        #expect(picture.height <= 454)
        #expect(picture.count(Palette.marker) > thumb - 20)
        // The other zoom has the same level now, and the button for that goes.
        timeline.levelEveryZoom()
        #expect(try draw().height <= picture.height - 30)
        // The line under Follow the pointer had its place already.
        let following = try draw()
        timeline.setFollowsPointer(false)
        #expect(try draw().height == following.height)
    }

    /// The tests draw with the system's font, which is narrower than the app's own.
    @Test func bothLinesUnderFollowThePointerFitTheirRoomInTheAppsFont() throws {
        let style = ZoomSettingsView.line
        let font = try #require(
            DesignFonts.font(DesignFonts.mono, in: DesignFontsTests.fonts, size: style.size, weight: style.weight))
        let width = EditorView.inspectorWidth - 2 * Spacing.s6
        for hint in [ZoomSettingsView.hints.fit, ZoomSettingsView.hints.zoomed] {
            let text = NSAttributedString(string: hint, attributes: [.font: font as NSFont])
            let frame = CTFramesetterCreateFrame(
                CTFramesetterCreateWithAttributedString(text), CFRange(),
                CGPath(rect: CGRect(x: 0, y: 0, width: width, height: 200), transform: nil), nil)
            #expect(CFArrayGetCount(CTFrameGetLines(frame)) == ZoomSettingsView.hintLines)
        }
    }
}

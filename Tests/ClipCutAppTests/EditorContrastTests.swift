import ClipCutCore
import ClipCutDesign
import SwiftUI
import Testing

@testable import ClipCutApp

/// The editor with Increase Contrast on: lighter, wider lines, in the same places.
@MainActor @Suite struct EditorContrastTests {
    func pictures(of view: some View) throws -> (usual: Picture, increased: Picture) {
        let usual = try Picture(of: view.environment(\._colorSchemeContrast, .standard))
        let increased = try Picture(of: view.environment(\._colorSchemeContrast, .increased))
        #expect((usual.width, usual.height) == (increased.width, increased.height))
        return (usual, increased)
    }

    @Test func trimmedFilmHasClearerStripesInALighterEdge() throws {
        func seconds(_ value: Int64) -> MediaTime { MediaTime(nanoseconds: value * 1_000_000_000) }
        let film = TimelineFilm(
            Timeline(sourceDuration: seconds(42), trim: TimeRange(start: seconds(10), end: seconds(42))))
        let drawing = TimelineDrawing(
            film: film, scale: TimelineScale(fitting: film, in: 1400), mark: nil, selectedSplice: nil,
            frameAspect: 16.0 / 9
        )
        .padding(.horizontal, TimelineDrawing.bleed)
        .frame(width: 1400 + 2 * TimelineDrawing.bleed, height: 180)
        .background(Color(Palette.bench200))
        let (usual, increased) = try pictures(of: drawing)
        // About 333 × 76 pt of film is trimmed, and nearly half of that is stripes. Without
        // the setting only the edge round it is in this colour.
        #expect(usual.count(Palette.bench700) < 1000)
        #expect(increased.count(Palette.bench700) > 6000)
        #expect(increased.count(Palette.acetate400) - usual.count(Palette.acetate400) > 600)
        // The places for the frames are no rules: they stay.
        #expect(increased.count(Palette.bench500) > 10_000)
    }

    /// Rows with a long run of a colour, which only the sliders' tracks have.
    func lines(_ picture: Picture, _ color: DesignColor) -> Int {
        (0..<picture.height).count { y in
            (0..<picture.width).count { picture.pixel($0, y, color).isColour } > 140
        }
    }

    @Test func aSlidersTrackIsLighterAndItsFillTaller() throws {
        func view(_ inspector: InspectorModel) -> some View {
            InspectorView(inspector: inspector).frame(width: EditorView.inspectorWidth)
        }
        // Enough padding for a fill of some length.
        let style = Style(padding: 28 / Style.referenceSize)
        let on = try pictures(of: view(InspectorModelTests().makeInspector(style: style)))
        #expect(lines(on.usual, Palette.acetate400) == 0)
        #expect(lines(on.increased, Palette.acetate400) >= 6)
        #expect(on.increased.count(Palette.acetate800) > on.usual.count(Palette.acetate800) + 40)
        // Without pointer data the cursor's slider is off: its track keeps to its label's colour.
        let off = try pictures(of: view(InspectorModelTests().makeInspector(style: style, events: nil)))
        #expect(lines(off.increased, Palette.acetate400) == lines(on.increased, Palette.acetate400) - 2)
        #expect(lines(off.increased, Palette.bench700) == 2)
    }

    @Test func aDisabledButtonStillLooksDisabled() throws {
        let undo = Button {
        } label: {
            Text("Undo").textStyle(Typography.label).padding(.horizontal, 14)
        }
        .buttonStyle(EditorButtonStyle(kind: .quiet))
        .padding(4)
        .background(Color(Palette.bench100))
        let on = try pictures(of: undo)
        let off = try pictures(of: undo.disabled(true))
        #expect(on.increased.count(Palette.acetate400) > on.usual.count(Palette.acetate400) + 150)
        #expect(off.usual.count(Palette.divider) > 150)
        #expect(off.increased.count(Palette.bench700) > off.usual.count(Palette.bench700) + 150)
        #expect(off.increased.count(Palette.acetate400) == 0)
    }

    @Test func theEditorDimsFurtherWhileASaveRuns() {
        #expect(ColorSchemeContrast.standard.heldOpacity == 0.4)
        #expect(ColorSchemeContrast.increased.heldOpacity == 0.25)
    }
}

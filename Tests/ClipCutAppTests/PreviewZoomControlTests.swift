import ClipCutDesign
import SwiftUI
import Testing

@testable import ClipCutApp

/// The control under the preview, drawn off screen.
@MainActor @Suite struct PreviewZoomControlTests {
    @Test func minusIsOffAtFitAndPlusAtFourTimes() throws {
        let model = try PreviewZoomTests().makeModel()
        func draw() throws -> Picture { try Picture(of: PreviewZoomControl(model: model)) }
        /// How much of a side is as light as the sign of one that can be pressed, 10 pt across.
        func lit(_ picture: Picture, _ columns: Range<Int>) -> Int {
            columns.reduce(0) { sum, x in
                sum + (2..<28).count { picture.pixel(x, $0, Palette.text).light > 150 }
            }
        }
        let (minus, plus) = (2..<29, 86..<112)
        let fitted = try draw()
        #expect(fitted.width == Int(PreviewZoomControl.width))
        #expect(fitted.height == 30)
        #expect(lit(fitted, minus) == 0)
        #expect(lit(fitted, plus) > 10)

        while model.canZoomIn { model.step(closer: true) }
        let closest = try draw()
        #expect(closest.width == fitted.width)
        #expect(lit(closest, minus) > 5)
        #expect(lit(closest, plus) == 0)
        // Yellow means a zoom in the video, and this is not one.
        #expect(closest.count(Palette.marker) == 0)
    }
}

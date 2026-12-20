import Foundation
import Testing

@testable import ClipCutCapture

@Suite struct CaptureRegionTests {
    let display = CGSize(width: 1512, height: 982)

    @Test func aWholeDisplayIsItsSizeInEvenPixels() throws {
        let region = try CaptureRegion(display: display, scale: 2, area: nil)
        #expect(region.sourceRect == nil && region.offset == .zero)
        #expect(region.width == 3024 && region.height == 1964)
        // To the nearest pixel, then down to even.
        let odd = try CaptureRegion(display: CGSize(width: 1025, height: 767.6), scale: 1, area: nil)
        #expect(odd.width == 1024 && odd.height == 768)
    }

    @Test func anAreaIsCountedFromTheDisplaysTopLeft() throws {
        // 936 by 536 points, 100 points from the left and 200 from the bottom.
        let area = CGRect(x: 100, y: 200, width: 936, height: 536)
        let region = try CaptureRegion(display: display, scale: 2, area: area)
        #expect(region.width == 1872 && region.height == 1072)
        #expect(region.sourceRect == CGRect(x: 100, y: 982 - 736, width: 936, height: 536))
        #expect(region.offset == CGPoint(x: 100, y: 246))
    }

    @Test func pixelsRoundDownToEvenAsTheSizeTagShowsThem() throws {
        // 101.3 points at @1.5 is 151.95 pixels: 150, and the area is cut to 100 points.
        let area = CGRect(x: 0, y: 0, width: 101.3, height: 64)
        let region = try CaptureRegion(display: display, scale: 1.5, area: area)
        #expect(region.width == 150 && region.height == 96)
        #expect(region.sourceRect?.width == 100)
        #expect(region.sourceRect?.height == 64)
        let top: CGFloat = 982 - 64
        #expect(region.sourceRect?.minY == top)
    }

    @Test func aFullDisplayAreaKeepsEveryPixel() throws {
        let area = CGRect(origin: .zero, size: display)
        let region = try CaptureRegion(display: display, scale: 2, area: area)
        #expect(region.sourceRect == CGRect(origin: .zero, size: display))
        #expect(region.width == 3024 && region.height == 1964)
    }

    @Test func refusesAnAreaOffTheDisplayOrTooSmall() {
        let refused = CaptureError.invalidConfiguration("the area must be on the display and at least 64 by 64 points")
        for area in [
            CGRect(x: -10, y: 0, width: 200, height: 200),
            CGRect(x: 1400, y: 0, width: 200, height: 200),
            CGRect(x: 0, y: 900, width: 200, height: 200),
            CGRect(x: 0, y: 0, width: 63, height: 200),
            CGRect(x: 0, y: 0, width: 200, height: 63.9),
            CGRect(x: CGFloat.nan, y: 0, width: 200, height: 200),
            CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 200),
        ] {
            #expect(throws: refused) { try CaptureRegion(display: display, scale: 2, area: area) }
        }
        // Half a point over an edge is rounding, and is kept on the display.
        let edge = try? CaptureRegion(display: display, scale: 2, area: CGRect(x: -0.4, y: 0, width: 200, height: 200))
        #expect(edge?.offset.x == 0)
    }

    @Test func refusesADisplayWithNoUsableScale() {
        for scale in [0, -1, Double.nan, Double.infinity] {
            #expect(throws: CaptureError.self) { try CaptureRegion(display: display, scale: scale, area: nil) }
        }
    }
}

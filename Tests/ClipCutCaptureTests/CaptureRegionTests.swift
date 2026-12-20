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

    @Test func aWindowAtItsStartingSizeFillsTheFrame() throws {
        // 800 by 600 points at @2: 1600 by 1200 pixels, from the window's own top left.
        let place = try #require(
            CaptureRegion.placement(of: CGRect(x: 40, y: 30, width: 800, height: 600), width: 1600, height: 1200))
        #expect(place == PointerPlacement(originX: 40, originY: 30, scale: 2))
    }

    @Test func aWindowMadeWiderIsScaledDownFromTheTopLeft() throws {
        // Twice as wide: half the scale, and 600 pixels free under it.
        let place = try #require(
            CaptureRegion.placement(of: CGRect(x: 40, y: 30, width: 1600, height: 600), width: 1600, height: 1200))
        #expect(place == PointerPlacement(originX: 40, originY: 30, scale: 1))
        let pixel = PointerTracker.Mapping(
            originX: place.originX, originY: place.originY, scale: place.scale, width: 1600, height: 1200
        ).pixel(40 + 1600, 30 + 600)
        #expect(pixel.x == 1600 && pixel.y == 600)
    }

    @Test func aWindowMadeSmallerIsScaledUpFromTheTopLeft() throws {
        // A quarter of the width and a quarter of the height but 1.5 times as tall for its
        // width: scaled by 4 to the height, with room on the right.
        let place = try #require(
            CaptureRegion.placement(of: CGRect(x: 0, y: 0, width: 200, height: 300), width: 1600, height: 1200))
        #expect(place.scale == 4)
        let mapping = PointerTracker.Mapping(
            originX: place.originX, originY: place.originY, scale: place.scale, width: 1600, height: 1200)
        #expect(mapping.pixel(0, 0) == (x: 0, y: 0))
        #expect(mapping.pixel(200, 300) == (x: 800, y: 1200))
    }

    @Test func aWindowWithNoSizeHasNoPlacement() {
        #expect(CaptureRegion.placement(of: CGRect(x: 0, y: 0, width: 0, height: 10), width: 100, height: 100) == nil)
        #expect(
            CaptureRegion.placement(of: CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10), width: 100, height: 100)
                == nil)
        #expect(CaptureRegion.placement(of: CGRect(x: 0, y: 0, width: 10, height: 10), width: 0, height: 100) == nil)
    }
}

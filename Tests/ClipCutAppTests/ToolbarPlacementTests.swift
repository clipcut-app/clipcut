import Foundation
import Testing

@testable import ClipCutApp

@Suite struct ToolbarPlacementTests {
    // A 1512 × 982 display with a 37 pt menu bar and a 70 pt Dock.
    let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let visible = CGRect(x: 0, y: 70, width: 1512, height: 875)

    @Test func opensCentredAboveTheBottom() {
        let frame = ToolbarPlacement.frame(display: display, visible: visible, savedOffset: nil)
        #expect(frame.size == ToolbarPlacement.barSize)
        #expect(frame.midX == display.midX)
        #expect(frame.minY == 120)
    }

    @Test func returnsToItsSavedSpot() {
        let saved = CGRect(x: 100, y: 600, width: 800, height: 92)
        let offset = ToolbarPlacement.offset(of: saved, on: display)
        let frame = ToolbarPlacement.frame(display: display, visible: visible, savedOffset: offset)
        #expect(frame == saved)
    }

    @Test func savedSpotsAreRelativeToTheirDisplay() {
        // The same display, now arranged to the left of the main one.
        let moved = display.offsetBy(dx: -1512, dy: 200)
        let offset = ToolbarPlacement.offset(of: CGRect(x: 100, y: 600, width: 800, height: 92), on: display)
        let frame = ToolbarPlacement.frame(
            display: moved, visible: visible.offsetBy(dx: -1512, dy: 200), savedOffset: offset)
        #expect(frame.origin == CGPoint(x: -1412, y: 800))
    }

    @Test func staysOnTheVisiblePartOfTheDisplay() {
        let offscreen = CGPoint(x: 1400, y: 960)
        let frame = ToolbarPlacement.frame(display: display, visible: visible, savedOffset: offscreen)
        #expect(visible.contains(frame))
        let below = ToolbarPlacement.frame(display: display, visible: visible, savedOffset: CGPoint(x: -50, y: 0))
        #expect(visible.contains(below))
    }

    /// The toolbar was 760 pt wide before it had a button for Settings.
    @Test func aSpotKeptForANarrowerBarStillFits() {
        let frame = ToolbarPlacement.frame(
            display: display, visible: visible, savedOffset: CGPoint(x: display.maxX - 760, y: 400))
        #expect(frame == CGRect(x: display.maxX - 800, y: 400, width: 800, height: 92))
    }

    @Test func pinsToTheLeftOnADisplayNarrowerThanTheBar() {
        let small = CGRect(x: 0, y: 0, width: 640, height: 480)
        let frame = ToolbarPlacement.frame(display: small, visible: small, savedOffset: nil)
        #expect(frame.minX == 0)
    }

    @Test func remembersOneSpotPerDisplay() {
        let defaults = UserDefaults(suiteName: "ToolbarPlacementTests-\(UUID().uuidString)")!
        let positions = ToolbarPositions(defaults: defaults)
        positions.save(CGPoint(x: 10, y: 20), forDisplay: "A")
        positions.save(CGPoint(x: 30, y: 40), forDisplay: "B")
        let reopened = ToolbarPositions(defaults: defaults)
        #expect(reopened.offset(forDisplay: "A") == CGPoint(x: 10, y: 20))
        #expect(reopened.offset(forDisplay: "B") == CGPoint(x: 30, y: 40))
        #expect(reopened.offset(forDisplay: "C") == nil)
    }

    @Test func ignoresMalformedStoredSpots() {
        let defaults = UserDefaults(suiteName: "ToolbarPlacementTests-\(UUID().uuidString)")!
        defaults.set(["A": [1.0], "B": [Double.nan, 2], "C": "x"], forKey: ToolbarPositions.key)
        let positions = ToolbarPositions(defaults: defaults)
        for display in ["A", "B", "C"] {
            #expect(positions.offset(forDisplay: display) == nil)
        }
    }

    @Test func theStatusSlipSitsUnderTheBarOrAboveItNearTheBottom() {
        let visible = CGRect(x: 0, y: 80, width: 1512, height: 870)
        let bar = CGRect(x: 356, y: 200, width: 800, height: 92)
        #expect(
            ToolbarPlacement.slipFrame(width: 420, bar: bar, visible: visible)
                == CGRect(x: 356, y: 140, width: 420, height: 52))
        let low = CGRect(x: 356, y: 100, width: 800, height: 92)
        #expect(
            ToolbarPlacement.slipFrame(width: 900, bar: low, visible: visible)
                == CGRect(x: 356, y: 200, width: 800, height: 52))
    }
}

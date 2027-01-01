import Foundation
import Testing

@testable import ClipCutApp

@Suite struct AreaSelectionTests {
    let size = CGSize(width: 1512, height: 982)

    func picker(area: CGRect? = nil) -> AreaSelection {
        AreaSelection(displaySize: size, area: area)
    }

    func drag(_ selection: inout AreaSelection, from: CGPoint, to: CGPoint, keepRatio: Bool = false) {
        selection.press(at: from)
        selection.drag(to: to, keepRatio: keepRatio)
        selection.release()
    }

    // MARK: Drawing

    @Test func drawsFromThePressPointInAnyDirection() {
        var selection = picker()
        drag(&selection, from: CGPoint(x: 500, y: 500), to: CGPoint(x: 900, y: 300))
        #expect(selection.area == CGRect(x: 500, y: 300, width: 400, height: 200))
        drag(&selection, from: CGPoint(x: 500, y: 600), to: CGPoint(x: 300, y: 900))
        #expect(selection.area == CGRect(x: 300, y: 600, width: 200, height: 300))
    }

    @Test func aNewDrawReplacesThePreviousArea() {
        var selection = picker(area: CGRect(x: 100, y: 100, width: 300, height: 300))
        drag(&selection, from: CGPoint(x: 1000, y: 800), to: CGPoint(x: 1200, y: 900))
        #expect(selection.area == CGRect(x: 1000, y: 800, width: 200, height: 100))
    }

    @Test func neverSmallerThan64Points() {
        var selection = picker()
        drag(&selection, from: CGPoint(x: 500, y: 500), to: CGPoint(x: 510, y: 490))
        #expect(selection.area == CGRect(x: 500, y: 436, width: 64, height: 64))
    }

    @Test func clampsToTheDisplay() {
        var selection = picker()
        drag(&selection, from: CGPoint(x: 1400, y: 50), to: CGPoint(x: 1800, y: -300))
        #expect(selection.area == CGRect(x: 1400, y: 0, width: 112, height: 64))
    }

    @Test func pointsAreWhole() {
        var selection = picker()
        drag(&selection, from: CGPoint(x: 100.5, y: 100.25), to: CGPoint(x: 300.5, y: 400.75))
        #expect(selection.area == CGRect(x: 101, y: 100, width: 200, height: 301))
    }

    // MARK: Moving and resizing

    @Test func dragInsideMovesAndStopsAtTheEdges() {
        var selection = picker(area: CGRect(x: 100, y: 100, width: 300, height: 200))
        #expect(selection.hit(CGPoint(x: 250, y: 200)) == .inside)
        drag(&selection, from: CGPoint(x: 250, y: 200), to: CGPoint(x: 350, y: 260))
        #expect(selection.area == CGRect(x: 200, y: 160, width: 300, height: 200))
        drag(&selection, from: CGPoint(x: 350, y: 260), to: CGPoint(x: -500, y: 2000))
        #expect(selection.area == CGRect(x: 0, y: 782, width: 300, height: 200))
    }

    @Test func bracketsAndEdgesAreGrips() {
        let selection = picker(area: CGRect(x: 100, y: 100, width: 300, height: 200))
        #expect(selection.hit(CGPoint(x: 100, y: 100)) == .grip(.bottomLeft))
        #expect(selection.hit(CGPoint(x: 125, y: 97)) == .grip(.bottomLeft))
        #expect(selection.hit(CGPoint(x: 403, y: 280)) == .grip(.topRight))
        #expect(selection.hit(CGPoint(x: 250, y: 300)) == .grip(.top))
        #expect(selection.hit(CGPoint(x: 96, y: 200)) == .grip(.left))
        #expect(selection.hit(CGPoint(x: 50, y: 50)) == .outside)
    }

    @Test func resizingKeepsTheOppositeCorner() {
        var selection = picker(area: CGRect(x: 100, y: 100, width: 300, height: 200))
        drag(&selection, from: CGPoint(x: 400, y: 300), to: CGPoint(x: 500, y: 350))
        #expect(selection.area == CGRect(x: 100, y: 100, width: 400, height: 250))
        drag(&selection, from: CGPoint(x: 250, y: 100), to: CGPoint(x: 250, y: 40))
        #expect(selection.area == CGRect(x: 100, y: 40, width: 400, height: 310))
    }

    @Test func resizingStopsAtTheMinimumInsteadOfFlipping() {
        var selection = picker(area: CGRect(x: 100, y: 100, width: 300, height: 200))
        drag(&selection, from: CGPoint(x: 400, y: 200), to: CGPoint(x: 20, y: 200))
        #expect(selection.area == CGRect(x: 100, y: 100, width: 64, height: 200))
    }

    @Test func shiftKeepsTheRatioFromThePress() {
        var selection = picker(area: CGRect(x: 100, y: 100, width: 400, height: 200))
        drag(&selection, from: CGPoint(x: 500, y: 300), to: CGPoint(x: 700, y: 310), keepRatio: true)
        #expect(selection.area == CGRect(x: 100, y: 100, width: 600, height: 300))
        // Past the display: the size stops where the width runs out.
        drag(&selection, from: CGPoint(x: 700, y: 400), to: CGPoint(x: 1500, y: 1500), keepRatio: true)
        #expect(selection.area == CGRect(x: 100, y: 100, width: 1412, height: 706))
    }

    @Test func shiftOnAnEdgeGrowsTheOtherSideAboutItsMiddle() {
        var selection = picker(area: CGRect(x: 100, y: 100, width: 400, height: 200))
        drag(&selection, from: CGPoint(x: 500, y: 200), to: CGPoint(x: 700, y: 200), keepRatio: true)
        #expect(selection.area == CGRect(x: 100, y: 50, width: 600, height: 300))
    }

    @Test func shiftPastTheOppositeEdgeStopsAtTheMinimum() {
        for distance in [200.0, 300.0] {
            var selection = picker(area: CGRect(x: 400, y: 400, width: 200, height: 100))
            drag(&selection, from: CGPoint(x: 600, y: 450), to: CGPoint(x: 600 - distance, y: 450), keepRatio: true)
            #expect(selection.area == CGRect(x: 400, y: 418, width: 128, height: 64))
        }
    }

    @Test func keysWaitUntilTheDragEnds() {
        var selection = picker(area: CGRect(x: 100, y: 100, width: 300, height: 200))
        selection.press(at: CGPoint(x: 250, y: 200))
        selection.nudge(.right, by: 10)
        selection.resize(.right, by: 1)
        #expect(selection.area == CGRect(x: 100, y: 100, width: 300, height: 200))
        selection.release()
        selection.nudge(.right, by: 10)
        #expect(selection.area?.minX == 110)
    }

    // MARK: Near the display's edges

    @Test func edgesStayWhereTheyAreDraggedNearTheDisplaysEdges() {
        var selection = picker()
        drag(&selection, from: CGPoint(x: 6, y: 976), to: CGPoint(x: 1508, y: 3))
        #expect(selection.area == CGRect(x: 6, y: 3, width: 1502, height: 973))

        selection = picker(area: CGRect(x: 300, y: 300, width: 200, height: 200))
        drag(&selection, from: CGPoint(x: 400, y: 400), to: CGPoint(x: 105, y: 877))
        #expect(selection.area == CGRect(x: 5, y: 777, width: 200, height: 200))

        selection = picker(area: CGRect(x: 300, y: 300, width: 200, height: 200))
        drag(&selection, from: CGPoint(x: 500, y: 500), to: CGPoint(x: 1510, y: 980))
        #expect(selection.area == CGRect(x: 300, y: 300, width: 1210, height: 680))
    }

    @Test func anEdgeGrabbedBesideItStillReachesTheDisplaysEdge() {
        let start = CGRect(x: 300, y: 300, width: 200, height: 200)
        var selection = picker(area: start)
        drag(&selection, from: CGPoint(x: 505, y: 505), to: CGPoint(x: 1512, y: 982))
        #expect(selection.area == CGRect(x: 300, y: 300, width: 1212, height: 682))
        selection = picker(area: start)
        drag(&selection, from: CGPoint(x: 295, y: 295), to: CGPoint(x: 0, y: 0))
        #expect(selection.area == CGRect(x: 0, y: 0, width: 500, height: 500))
        // With Shift, here up to the top.
        selection = picker(area: start)
        drag(&selection, from: CGPoint(x: 505, y: 505), to: CGPoint(x: 900, y: 982), keepRatio: true)
        #expect(selection.area == CGRect(x: 300, y: 300, width: 682, height: 682))
        // Short of the display's edge it keeps its distance from the pointer.
        selection = picker(area: start)
        drag(&selection, from: CGPoint(x: 505, y: 400), to: CGPoint(x: 1511, y: 400))
        #expect(selection.area == CGRect(x: 300, y: 300, width: 1206, height: 200))
    }

    @Test func aDrawFromCornerToCornerFillsTheDisplay() {
        var selection = picker()
        drag(&selection, from: CGPoint(x: 0, y: 981.99), to: CGPoint(x: 1511.99, y: 0.01))
        #expect(selection.area == CGRect(x: 0, y: 0, width: 1512, height: 982))
    }

    // MARK: Keys

    @Test func arrowsNudgeAndOptionArrowsResize() {
        var selection = picker(area: CGRect(x: 100, y: 100, width: 300, height: 200))
        selection.nudge(.right, by: 1)
        selection.nudge(.up, by: 10)
        #expect(selection.area == CGRect(x: 101, y: 110, width: 300, height: 200))
        selection.resize(.right, by: 1)
        selection.resize(.down, by: 1)
        #expect(selection.area == CGRect(x: 101, y: 109, width: 301, height: 201))
        selection.resize(.left, by: 1)
        selection.resize(.up, by: 1)
        #expect(selection.area == CGRect(x: 101, y: 110, width: 300, height: 200))
        selection.resize(.right, by: 10)
        selection.resize(.down, by: 10)
        #expect(selection.area == CGRect(x: 101, y: 100, width: 310, height: 210))
        selection.nudge(.left, by: 1000)
        #expect(selection.area?.minX == 0)
    }

    @Test func theFirstAreaIsHalfTheDisplayInItsMiddle() {
        var selection = AreaSelection(displaySize: CGSize(width: 1512, height: 982), area: nil)
        #expect(selection.accessibilityValue(scale: 2) == "No area chosen")
        selection.makeFirst()
        #expect(selection.area == CGRect(x: 378, y: 245, width: 756, height: 491))
        #expect(selection.accessibilityValue(scale: 2) == "756 by 491 points, 378 from the left, 246 from the top")
        // Only the first one: an area that is there stays.
        selection.nudge(.left, by: 10)
        selection.makeFirst()
        #expect(selection.area?.minX == 368)
    }

    @Test func theFirstAreaIsInWholePointsOnAnOddDisplay() {
        var selection = AreaSelection(displaySize: CGSize(width: 1367, height: 769), area: nil)
        selection.makeFirst()
        #expect(selection.area == CGRect(x: 341, y: 192, width: 684, height: 385))
    }

    // MARK: Size tag

    @Test func encodedSizeIsEvenPixels() {
        #expect(
            AreaSelection.encodedSize(CGSize(width: 937, height: 537), scale: 1) == PixelSize(width: 936, height: 536))
        #expect(
            AreaSelection.encodedSize(CGSize(width: 937, height: 537), scale: 2) == PixelSize(width: 1874, height: 1074)
        )
    }

    @Test func tagShowsRoundedPointsAndScale() {
        #expect(AreaSelection.tag(for: CGSize(width: 936, height: 536), scale: 2) == "936 × 536  @2×")
        #expect(AreaSelection.tag(for: CGSize(width: 937, height: 537), scale: 1) == "936 × 536  @1×")
        let area = picker(area: CGRect(x: 100, y: 200, width: 937, height: 537))
        #expect(area.accessibilityValue(scale: 1) == "936 by 536 points, 100 from the left, 245 from the top")
    }

    @Test func tagHangsBelowThenAboveThenInside() {
        let tag = CGSize(width: 120, height: 22)
        let selection = picker()
        let below = selection.tagFrame(for: CGRect(x: 100, y: 32, width: 300, height: 200), tagSize: tag)
        #expect(below == CGRect(x: 94, y: 0, width: 120, height: 22))
        let above = selection.tagFrame(for: CGRect(x: 100, y: 31, width: 300, height: 200), tagSize: tag)
        #expect(above == CGRect(x: 94, y: 241, width: 120, height: 22))
        let inside = selection.tagFrame(for: CGRect(x: 0, y: 0, width: 1512, height: 982), tagSize: tag)
        #expect(inside == CGRect(x: 10, y: 10, width: 120, height: 22))
    }

    @Test func tagStaysWithinTheDisplaySides() {
        let tag = CGSize(width: 120, height: 22)
        let selection = picker()
        #expect(selection.tagFrame(for: CGRect(x: 0, y: 400, width: 300, height: 200), tagSize: tag).minX == 0)
        let narrow = selection.tagFrame(for: CGRect(x: 1440, y: 400, width: 72, height: 200), tagSize: tag)
        #expect(narrow.maxX == 1512)
    }

    @Test func bracketsMoveInsideAtTheDisplayEdges() {
        let selection = picker()
        #expect(
            selection.bracketsInside(CGRect(x: 100, y: 100, width: 300, height: 200))
                == BracketSides(left: false, right: false, bottom: false, top: false))
        #expect(
            selection.bracketsInside(CGRect(x: 0, y: 0, width: 1512, height: 982))
                == BracketSides(left: true, right: true, bottom: true, top: true))
        #expect(
            selection.bracketsInside(CGRect(x: 5, y: 6, width: 300, height: 200))
                == BracketSides(left: true, right: false, bottom: false, top: false))
    }

    @Test func windowListFramesBecomeDisplayPoints() {
        // A window 100 pt below the top of a 982 pt main display, 600 pt tall.
        let onMain = AreaSelection.localFrame(
            windowBounds: CGRect(x: 200, y: 100, width: 800, height: 600),
            display: CGRect(x: 0, y: 0, width: 1512, height: 982), mainDisplayHeight: 982)
        #expect(onMain == CGRect(x: 200, y: 282, width: 800, height: 600))
        // A 1080 pt display to the right, its top 98 pt above the main one's.
        let right = CGRect(x: 1512, y: 0, width: 1920, height: 1080)
        let onRight = AreaSelection.localFrame(
            windowBounds: CGRect(x: 1612, y: -48, width: 400, height: 300), display: right, mainDisplayHeight: 982)
        #expect(onRight == CGRect(x: 100, y: 730, width: 400, height: 300))
    }

    // MARK: Memory

    @Test func opensWithAValidSavedAreaOnly() {
        #expect(picker(area: CGRect(x: 10, y: 10, width: 100, height: 100)).area != nil)
        #expect(picker(area: CGRect(x: 10, y: 10, width: 30, height: 100)).area == nil)
        #expect(picker(area: CGRect(x: 1500, y: 10, width: 100, height: 100)).area == nil)
        #expect(picker(area: CGRect(x: CGFloat.nan, y: 10, width: 100, height: 100)).area == nil)
    }

    @Test func remembersTheLastAreaPerDisplay() throws {
        let defaults = try #require(UserDefaults(suiteName: "AreaSelectionTests.memory"))
        defaults.removePersistentDomain(forName: "AreaSelectionTests.memory")
        defer { defaults.removePersistentDomain(forName: "AreaSelectionTests.memory") }
        let memory = AreaMemory(defaults: defaults)
        let area = CGRect(x: 10, y: 20, width: 300, height: 200)
        memory.save(area, forDisplay: "A")
        #expect(memory.area(forDisplay: "A") == area)
        #expect(memory.area(forDisplay: "B") == nil)
        defaults.set(["A": [1.0, 2.0, 3.0]], forKey: AreaMemory.key)
        #expect(memory.area(forDisplay: "A") == nil)
        defaults.set(["A": [1.0, 2.0, Double.infinity, 100.0]], forKey: AreaMemory.key)
        #expect(memory.area(forDisplay: "A") == nil)
    }
}

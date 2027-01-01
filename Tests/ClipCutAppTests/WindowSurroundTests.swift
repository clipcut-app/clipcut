import AppKit
import Foundation
import Testing

@testable import ClipCutApp

/// Where the dark and the brackets around a recorded window go.
@Suite struct WindowSurroundPlacesTests {
    static let main = CGRect(x: 0, y: 0, width: 1000, height: 800)
    /// Right of the main display, its bottom 100 points higher.
    static let second = CGRect(x: 1000, y: 100, width: 1000, height: 800)
    static let window = CGRect(x: 200, y: 150, width: 400, height: 300)

    func surround(_ window: CGRect, under covers: [CGRect] = []) -> WindowSurround {
        WindowSurround(display: Self.main, window: window, covers: covers)
    }

    func size(_ rects: [CGRect]) -> CGFloat { rects.reduce(0) { $0 + $1.width * $1.height } }

    func overlap(_ one: CGRect, _ two: CGRect) -> Bool {
        let shared = one.intersection(two)
        return shared.width > 0 && shared.height > 0
    }

    @Test(
        arguments: [
            (window, [], 120_000),
            // Its left half, then also its bottom half, then the same again from a window in between.
            (window, [CGRect(x: 0, y: 0, width: 400, height: 800)], 60_000),
            (
                window, [CGRect(x: 0, y: 0, width: 400, height: 800), CGRect(x: 100, y: 100, width: 900, height: 200)],
                30_000
            ),
            (
                window,
                [CGRect(x: 300, y: 200, width: 100, height: 100), CGRect(x: 350, y: 250, width: 100, height: 100)],
                102_500
            ),
            (
                window,
                [CGRect(x: 300, y: 200, width: 100, height: 100), CGRect(x: 310, y: 210, width: 20, height: 20)],
                110_000
            ),
            // Beside it, and all over it.
            (window, [CGRect(x: 600, y: 150, width: 100, height: 300)], 120_000),
            (window, [CGRect(x: 100, y: 100, width: 600, height: 600)], 0),
            // Partly off the display, and as wide as it.
            (CGRect(x: 900, y: 700, width: 400, height: 300), [], 10_000),
            (
                CGRect(x: -50, y: 300, width: 1100, height: 100), [CGRect(x: -50, y: 300, width: 550, height: 50)],
                75_000
            ),
        ] as [(CGRect, [CGRect], CGFloat)])
    func onlyWhatCanBeSeenOfTheWindowIsBright(window: CGRect, covers: [CGRect], bright: CGFloat) {
        let dark = surround(window, under: covers).dark
        #expect(size(dark) == 800_000 - bright)
        for (index, part) in dark.enumerated() {
            #expect(Self.main.contains(part))
            #expect(!dark.dropFirst(index + 1).contains { overlap($0, part) })
            // Dark is outside the window or under one of those in front.
            let over = part.intersection(window)
            #expect(!overlap(part, window) || covers.contains { $0.contains(over) })
        }
    }

    @Test func theBracketsStayAtTheWindowsCorners() {
        let pane = surround(Self.window).pane
        #expect(pane.arms.edges.count == 8)
        #expect(pane.arms.edges.contains(CGRect(x: 194, y: 450, width: 36, height: 6)))
        #expect(!pane.arms.edges.contains { overlap($0, Self.window) })
        #expect(pane.frame == Self.main)
        // Also where other windows cover them.
        #expect(surround(Self.window, under: [Self.main]).pane.arms == pane.arms)
        // None at a corner off the display, and an arm ends at its edge.
        let corner = surround(CGRect(x: -100, y: -100, width: 120, height: 120)).pane.arms.edges
        #expect(corner == [CGRect(x: 0, y: 20, width: 26, height: 6), CGRect(x: 20, y: 0, width: 6, height: 26)])
    }

    static func display(_ frame: CGRect, notch: CGFloat = 0) -> BarDisplay {
        BarDisplay(id: "\(frame)", name: "", frame: frame, visible: frame, notch: notch)
    }

    /// From the top left of the main display, as the window server says it.
    func all(_ bounds: CGRect, spansDisplays: Bool = false) -> [WindowSurround] {
        WindowSurround.all(
            around: WindowPlace(bounds: bounds, covers: [bounds.insetBy(dx: 50, dy: 50)]),
            displays: [Self.display(Self.main), Self.display(Self.second)], mainDisplayHeight: 800,
            spansDisplays: spansDisplays)
    }

    @Test func theDarkIsOnTheDisplayThatShowsTheWindow() {
        let bounds = CGRect(x: 1100, y: 200, width: 400, height: 300)
        let second = WindowSurround(
            display: Self.second, window: CGRect(x: 100, y: 200, width: 400, height: 300),
            covers: [CGRect(x: 150, y: 250, width: 300, height: 200)])
        #expect(all(bounds) == [second])
        #expect(all(bounds, spansDisplays: true) == [second])
        // Off every display, as well as filling one, leaves nothing to mark.
        #expect(all(CGRect(x: 0, y: 3000, width: 400, height: 300)).isEmpty)
        #expect(all(CGRect(x: 0, y: 0, width: 1000, height: 800)).isEmpty)
    }

    @Test func inFullScreenNothingIsDarkBesideTheCamera() {
        let shown = { (bounds: CGRect) in
            WindowSurround.all(
                around: WindowPlace(bounds: bounds), displays: [Self.display(Self.main, notch: 32)],
                mainDisplayHeight: 800, spansDisplays: false)
        }
        #expect(shown(CGRect(x: 0, y: 32, width: 1000, height: 768)).isEmpty)
        #expect(shown(CGRect(x: 0, y: 32, width: 1000, height: 700)).count == 1)
    }

    @Test func acrossTwoDisplaysEachThatShowsItIsDark() {
        // 100 points of it on the main display and 300 on the second.
        let bounds = CGRect(x: 900, y: 200, width: 400, height: 300)
        #expect(all(bounds).map(\.display) == [Self.second])
        let both = all(bounds, spansDisplays: true)
        #expect(both.map(\.display) == [Self.main, Self.second])
        #expect(
            both.map(\.window) == [
                CGRect(x: 900, y: 300, width: 400, height: 300), CGRect(x: -100, y: 200, width: 400, height: 300),
            ])
        // As much on one as on the other is still one display.
        #expect(all(CGRect(x: 800, y: 200, width: 400, height: 300)).count == 1)
    }

    @Test func whatIsInFrontOfTheWindow() throws {
        func window(_ id: UInt32, pid: Int32 = 10, layer: Int = 0) -> ScreenWindow {
            ScreenWindow(
                id: id, processID: pid, layer: layer, bounds: CGRect(x: Int(id), y: 0, width: 100, height: 100),
                app: "", title: "")
        }
        let windows = [
            // A clear window over the display, a menu, the Dock, and the Dock's for Mission Control.
            window(1, layer: 1000), window(2, layer: 101), window(3, pid: 2, layer: 20), window(4, pid: 2, layer: 18),
            // ClipCut's strip, a palette of the recorded app, another app's window and its palette.
            window(5, pid: 1, layer: 3), window(6, layer: 3), window(7, pid: 20), window(8, pid: 20, layer: 3),
            // A sheet, then the window, and what is behind it.
            window(9), window(10), window(11, pid: 20),
        ]
        let place = try #require(
            WindowPlace(of: 10, ownedBy: 10, in: windows, ownProcess: 1, displays: [Self.main]))
        #expect(place.bounds.minX == 10)
        #expect(place.covers.map(\.minX) == [7, 8])
        // Closed, and its number another process's now.
        #expect(WindowPlace(of: 12, ownedBy: 10, in: windows, ownProcess: 1, displays: []) == nil)
        #expect(WindowPlace(of: 10, ownedBy: 20, in: windows, ownProcess: 1, displays: []) == nil)
    }

    /// Some apps draw on a clear window over all of a display. One that isn't clear would hide
    /// the recorded window, and is at the layer of ordinary windows.
    @Test func aFloatingWindowOverAWholeDisplayIsNotInFront() throws {
        func window(_ id: UInt32, pid: Int32 = 20, layer: Int, _ bounds: CGRect) -> ScreenWindow {
            ScreenWindow(id: id, processID: pid, layer: layer, bounds: bounds, app: "", title: "")
        }
        let windows = [
            window(1, layer: 3, Self.main), window(2, layer: 3, Self.main.insetBy(dx: -5, dy: -5)),
            window(3, layer: 3, Self.window), window(4, layer: 0, Self.main),
            window(10, pid: 10, layer: 0, Self.window),
        ]
        let place = try #require(
            WindowPlace(of: 10, ownedBy: 10, in: windows, ownProcess: 1, displays: [Self.second, Self.main]))
        #expect(place.covers == [Self.window, Self.main])
    }

    @MainActor @Test func itsPlaceIsReadWithoutNamesOrWindowsNobodySees() {
        let info = { (id: UInt32, alpha: Double) -> [String: Any] in
            [
                kCGWindowNumber as String: id, kCGWindowOwnerPID as String: Int32(10), kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: alpha, kCGWindowOwnerName as String: "Notes",
                kCGWindowName as String: "Diary",
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 10, height: 10).dictionaryRepresentation,
            ]
        }
        let windows = WindowPickerController.windows([info(1, 0), info(2, 1)], named: false)
        #expect(windows.map(\.id) == [2])
        #expect(windows.allSatisfy { $0.title.isEmpty && $0.app.isEmpty })
        #expect(WindowPickerController.windows([info(2, 1)]).first?.title == "Diary")
    }
}

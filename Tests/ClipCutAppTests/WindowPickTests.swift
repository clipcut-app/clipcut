import Foundation
import Testing

@testable import ClipCutApp

@Suite struct WindowPickTests {
    func window(_ id: UInt32, _ bounds: CGRect, pid: Int32 = 100, layer: Int = 0) -> ScreenWindow {
        ScreenWindow(id: id, processID: pid, layer: layer, bounds: bounds, app: "App \(id)", title: "Title \(id)")
    }

    @Test func picksTheFrontmostWindowUnderThePointer() {
        let front = window(1, CGRect(x: 100, y: 100, width: 400, height: 300))
        let back = window(2, CGRect(x: 0, y: 0, width: 800, height: 600))
        let windows = [front, back]
        #expect(WindowPick.window(at: CGPoint(x: 200, y: 200), in: windows, ownProcess: 1) == front)
        #expect(WindowPick.window(at: CGPoint(x: 50, y: 50), in: windows, ownProcess: 1) == back)
        #expect(WindowPick.window(at: CGPoint(x: 900, y: 50), in: windows, ownProcess: 1) == nil)
    }

    @Test func aMenuOrClipCutsOwnWindowOnTopPicksNothing() {
        let back = window(2, CGRect(x: 0, y: 0, width: 800, height: 600))
        let menu = window(3, CGRect(x: 100, y: 0, width: 200, height: 300), layer: 101)
        let toolbar = window(4, CGRect(x: 0, y: 500, width: 760, height: 92), pid: 1)
        let windows = [menu, toolbar, back]
        #expect(WindowPick.window(at: CGPoint(x: 150, y: 100), in: windows, ownProcess: 1) == nil)
        #expect(WindowPick.window(at: CGPoint(x: 400, y: 550), in: windows, ownProcess: 1) == nil)
        #expect(WindowPick.window(at: CGPoint(x: 600, y: 100), in: windows, ownProcess: 1) == back)
    }

    @Test func tinyWindowsAreNotFilmable() {
        let badge = window(5, CGRect(x: 10, y: 10, width: 40, height: 200))
        #expect(WindowPick.window(at: CGPoint(x: 20, y: 20), in: [badge], ownProcess: 1) == nil)
        let small = window(6, CGRect(x: 10, y: 10, width: 64, height: 64))
        #expect(WindowPick.window(at: CGPoint(x: 20, y: 20), in: [small], ownProcess: 1) == small)
    }

    @Test func theChoiceNamesTheAppAndTitle() {
        let choice = WindowPick.choice(for: window(9, CGRect(x: 0, y: 0, width: 100, height: 100)))
        #expect(choice == WindowChoice(id: 9, processID: 100, app: "App 9", title: "Title 9"))
    }

    @Test func theListGroupsWindowsByAppFrontToBack() {
        let size = CGRect(x: 0, y: 0, width: 400, height: 300)
        func titled(_ id: UInt32, pid: Int32, app: String, layer: Int = 0, bounds: CGRect = size) -> ScreenWindow {
            ScreenWindow(id: id, processID: pid, layer: layer, bounds: bounds, app: app, title: "Title \(id)")
        }
        let windows = [
            titled(1, pid: 10, app: "Safari"),
            titled(2, pid: 1, app: "ClipCut"),
            titled(3, pid: 20, app: "Finder"),
            titled(4, pid: 10, app: "Safari"),
            titled(5, pid: 30, app: "Dock", layer: 20),
            titled(6, pid: 20, app: "Finder", bounds: CGRect(x: 0, y: 0, width: 40, height: 40)),
        ]
        let sections = WindowList.sections(windows, ownProcess: 1)
        #expect(sections.map(\.app) == ["Safari", "Finder"])
        #expect(sections.map { $0.windows.map(\.id) } == [[1, 4], [3]])
    }

    @Test func itemsNameTheWindowAndCutLongTitles() {
        var item = window(1, CGRect(x: 0, y: 0, width: 400, height: 300))
        #expect(WindowList.itemTitle(for: item) == "Title 1")
        item.title = "  "
        #expect(WindowList.itemTitle(for: item) == "Untitled window")
        item.title = String(repeating: "a", count: 60)
        #expect(WindowList.itemTitle(for: item) == item.title)
        item.title = String(repeating: "a", count: 61)
        #expect(WindowList.itemTitle(for: item) == String(repeating: "a", count: 59) + "…")
    }
}

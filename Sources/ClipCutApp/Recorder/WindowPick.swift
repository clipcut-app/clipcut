import Foundation

/// A window another app has on screen, as the window picker sees it. Bounds are in global
/// points from the top-left of the main display, as the window server gives them.
struct ScreenWindow: Equatable, Sendable {
    var id: UInt32
    var processID: Int32
    /// 0 for ordinary windows; menus, the Dock and panels sit on other layers.
    var layer: Int
    var bounds: CGRect
    var app: String
    var title: String
}

/// Finds the window under the pointer for the window picker: the frontmost ordinary window
/// of another app that is big enough to film.
enum WindowPick {
    /// Smaller windows are tool tips, badges and other bits, not something to film.
    static let smallestSide: CGFloat = 64

    /// `windows` front to back, as the window server lists them. `point` in the same
    /// global points as their bounds.
    static func window(at point: CGPoint, in windows: [ScreenWindow], ownProcess: Int32) -> ScreenWindow? {
        windows.first { window in
            window.bounds.contains(point)
        }.flatMap { front in
            // The frontmost window under the pointer decides, even if it cannot be filmed:
            // a menu or ClipCut's own bar over a window does not pick the window below.
            isFilmable(front, ownProcess: ownProcess) ? front : nil
        }
    }

    static func isFilmable(_ window: ScreenWindow, ownProcess: Int32) -> Bool {
        window.layer == 0 && window.processID != ownProcess
            && window.bounds.width >= smallestSide && window.bounds.height >= smallestSide
    }

    /// What the toolbar's readout names: the app, and the window's title when it has one.
    static func choice(for window: ScreenWindow) -> WindowChoice {
        WindowChoice(id: window.id, processID: window.processID, app: window.app, title: window.title)
    }
}

/// The windows the SOURCE readout's menu lists in Window mode, grouped by app.
enum WindowList {
    struct Section: Equatable, Sendable {
        var app: String
        var windows: [ScreenWindow]
    }

    /// Longer titles are cut short with an ellipsis, so the menu stays a readable width.
    static let longestTitle = 60
    static let untitled = "Untitled window"
    static let pointAt = "Point at a window…"
    static let empty = "No windows to film. Open one and it will show up here."

    /// `windows` front to back, as the window server lists them. Apps come in the order of
    /// their frontmost window, and each app's windows front to back. Only windows the picker
    /// could film are listed.
    static func sections(_ windows: [ScreenWindow], ownProcess: Int32) -> [Section] {
        var sections: [Section] = []
        var index: [Int32: Int] = [:]
        for window in windows where WindowPick.isFilmable(window, ownProcess: ownProcess) {
            if let at = index[window.processID] {
                sections[at].windows.append(window)
            } else {
                index[window.processID] = sections.count
                sections.append(Section(app: window.app, windows: [window]))
            }
        }
        return sections
    }

    /// A menu item's text: the window's title, cut short, or "Untitled window".
    static func itemTitle(for window: ScreenWindow) -> String {
        let title = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return untitled }
        guard title.count > longestTitle else { return title }
        let kept = title.prefix(longestTitle - 1).trimmingCharacters(in: .whitespaces)
        return kept + "…"
    }
}
